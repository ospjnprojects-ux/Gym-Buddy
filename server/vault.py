"""GymBuddy encrypted-backup vault (0.13.0, CONTRACT ADDENDUM Z) and device sessions.

The server stores OPAQUE CIPHERTEXT only. The phone generates the key, encrypts every item and picks the
(HMAC-derived) item ids. There is no endpoint that takes, returns or derives key material, and nothing here
ever looks inside a blob: sizes and counts are the only things this module can see.

Items live in the SQLite table vault_items (one latest blob per (user_id, item_id), per-user monotonic seq).
Media live on disk under <data>/vault/<user_id>/<id> (resumable, ranged). Item and media ids are never logged
(see admin.redact). No module-level import of main (main imports this module)."""
import base64
import binascii
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import threading
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Callable, List, Optional

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel

import media as _media
import mcp_tools as T

VAULT_DIR = T.DATA / "vault"
ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,128}$")
_UID_RE = re.compile(r"^[0-9a-f]{32}$")
MAX_ITEMS = 100
MAX_ITEM_BYTES = 1024 * 1024
ITEMS_BODY_CAP = 24 * 1024 * 1024  # JSON body of PUT /api/vault/items (base64 inflates by 4/3)
MEDIA_MAX = 256 * 1024 * 1024  # one (encrypted) media file
MEDIA_REQ_CAP = 65 * 1024 * 1024  # one PUT chunk request
CHANGES_BYTE_CAP = 8 * 1024 * 1024  # decoded blob bytes per GET /changes page (at least one item always fits)
PARTIAL_MAX_AGE_S = 3 * 24 * 3600
VAULT_QUOTA = int(os.environ.get("GYMBUDDY_VAULT_QUOTA") or 2 * 1024 ** 3)  # items + media, per user
DEVICE_TOUCH_S = 60

ITEMS_DDL = """CREATE TABLE IF NOT EXISTS vault_items (
    user_id TEXT NOT NULL, item_id TEXT NOT NULL, seq INTEGER NOT NULL, size INTEGER NOT NULL,
    received_at TEXT NOT NULL, blob BLOB NOT NULL, PRIMARY KEY (user_id, item_id))"""
META_DDL = """CREATE TABLE IF NOT EXISTS vault_meta (
    user_id TEXT PRIMARY KEY, last_seq INTEGER NOT NULL DEFAULT 0, last_upload_at TEXT)"""
MEDIA_DDL = """CREATE TABLE IF NOT EXISTS vault_media (
    user_id TEXT NOT NULL, id TEXT NOT NULL, bytes INTEGER NOT NULL, created_at TEXT NOT NULL,
    PRIMARY KEY (user_id, id))"""
DEVICES_DDL = """CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY, user_id TEXT NOT NULL, name TEXT NOT NULL, created_at TEXT NOT NULL,
    last_seen_at TEXT NOT NULL, revoked_at TEXT)"""
RECOVERY_DDL = """CREATE TABLE IF NOT EXISTS vault_recovery (
    user_id TEXT PRIMARY KEY, auth_hash TEXT NOT NULL, salt TEXT NOT NULL, params TEXT NOT NULL,
    server_secret TEXT NOT NULL, blob BLOB NOT NULL, proof_hash TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 1,
    fails INTEGER NOT NULL DEFAULT 0, locked_until TEXT, updated_at TEXT NOT NULL)"""


def migrate(c, cols: Callable) -> None:
    """Called by main.init_db inside its transaction. Additive only; old rows untouched."""
    c.execute(ITEMS_DDL)
    c.execute("CREATE INDEX IF NOT EXISTS idx_vault_items_seq ON vault_items(user_id, seq)")
    c.execute(META_DDL)
    c.execute(MEDIA_DDL)
    c.execute(DEVICES_DDL)
    c.execute(RECOVERY_DDL)  # 0.13.1 (ADDENDUM Z2): PIN + object recovery package guard
    c.execute("CREATE INDEX IF NOT EXISTS idx_devices_user ON devices(user_id)")
    if "device_id" not in cols(c, "auth_tokens"):
        c.execute("ALTER TABLE auth_tokens ADD COLUMN device_id TEXT")  # NULL = existing token, adopted lazily


# --------------------------------------------------------------------------- errors
def err(status: int, code: str, message: str, **extra) -> JSONResponse:
    return JSONResponse({"error": code, "message": message, "detail": message, **extra}, status_code=status)


class VaultError(Exception):
    def __init__(self, status: int, code: str, message: str, **extra):
        self.resp = err(status, code, message, **extra)


# ----------------------------------------------------------------------------- devices
def clean_device_name(x) -> str:
    s = re.sub(r"[\x00-\x1f\x7f]", "", str(x or "")).strip()[:64]
    return s or "Unknown device"


def _iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def new_device(c, uid: str, name, now: str, created: Optional[str] = None) -> str:
    did = secrets.token_hex(8)
    c.execute("INSERT INTO devices(id,user_id,name,created_at,last_seen_at,revoked_at) VALUES(?,?,?,?,?,NULL)",
              (did, uid, clean_device_name(name), created or now, now))
    return did


def touch_device(c, did: str, now: str) -> None:
    """last_seen_at, written at most once a minute per device (no write per request)."""
    limit = _iso(datetime.now(timezone.utc) - timedelta(seconds=DEVICE_TOUCH_S))
    c.execute("UPDATE devices SET last_seen_at=? WHERE id=? AND last_seen_at<?", (now, did, limit))


def revoke_user_devices(c, uid: str, now: str) -> None:
    c.execute("UPDATE devices SET revoked_at=? WHERE user_id=? AND revoked_at IS NULL", (now, uid))


def device_view(r, current: Optional[str] = None, admin: bool = False) -> dict:
    d = {"id": r["id"], "name": r["name"], "created_at": r["created_at"], "last_seen_at": r["last_seen_at"],
         "current": r["id"] == current}
    if admin:
        d.update(user_id=r["user_id"], username=r["username"], revoked=r["revoked_at"] is not None,
                 revoked_at=r["revoked_at"])
    return d


def list_devices(c, now: str, uid: Optional[str] = None, include_revoked: bool = False,
                 current: Optional[str] = None, admin: bool = False) -> list:
    """Live devices = not revoked and with an unexpired token. Newest activity first."""
    q = ("SELECT d.*, u.username FROM devices d JOIN users u ON u.id=d.user_id WHERE 1=1")
    a: list = []
    if uid:
        q += " AND d.user_id=?"
        a.append(uid)
    if not include_revoked:
        q += (" AND d.revoked_at IS NULL AND EXISTS (SELECT 1 FROM auth_tokens t WHERE t.device_id=d.id "
              "AND t.expires_at>=?)")
        a.append(now)
    q += " ORDER BY d.last_seen_at DESC"
    return [device_view(r, current, admin) for r in c.execute(q, a)]


# ------------------------------------------------------------------------- shared helpers
def valid_uid(x: str) -> bool:
    return isinstance(x, str) and bool(_UID_RE.match(x))


def user_dir(uid: str) -> Path:
    if not valid_uid(uid):
        raise ValueError("bad user id")
    return VAULT_DIR / uid


def media_path(uid: str, mid: str) -> Path:
    if not valid_uid(uid) or not ID_RE.match(mid):
        raise ValueError("bad id")
    return VAULT_DIR / uid / mid


def part_path(uid: str, mid: str) -> Path:
    return VAULT_DIR / uid / f".{mid}.part"


def decode_blob(s) -> bytes:
    if not isinstance(s, str) or not s:
        raise ValueError("empty")
    s = s.replace("-", "+").replace("_", "/")  # tolerate url-safe input
    s += "=" * (-len(s) % 4)
    return base64.b64decode(s, validate=True)


def item_bytes(c, uid: str) -> int:
    return int(c.execute("SELECT COALESCE(SUM(size),0) FROM vault_items WHERE user_id=?", (uid,)).fetchone()[0])


def media_bytes(c, uid: str, exclude: Optional[str] = None) -> int:
    q, a = "SELECT COALESCE(SUM(bytes),0) FROM vault_media WHERE user_id=?", [uid]
    if exclude:
        q += " AND id!=?"
        a.append(exclude)
    return int(c.execute(q, a).fetchone()[0])


def partial_bytes(uid: str, exclude: Optional[str] = None) -> int:
    n = 0
    d = VAULT_DIR / uid
    if d.is_dir():
        for p in d.glob(".*.part"):
            if exclude and p.name == f".{exclude}.part":
                continue
            try:
                n += p.stat().st_size
            except OSError:
                pass
    return n


def used_bytes(c, uid: str, exclude_media: Optional[str] = None) -> int:
    return item_bytes(c, uid) + media_bytes(c, uid, exclude_media) + partial_bytes(uid, exclude_media)


def sweep_partials(uid: str) -> None:
    import time
    d = VAULT_DIR / uid
    if d.is_dir():
        for p in d.glob(".*.part"):
            try:
                if time.time() - p.stat().st_mtime > PARTIAL_MAX_AGE_S:
                    p.unlink()
            except OSError:
                pass


def stats_for(c, uid: str) -> dict:
    m = c.execute("SELECT last_seq, last_upload_at FROM vault_meta WHERE user_id=?", (uid,)).fetchone()
    n = int(c.execute("SELECT COUNT(*) FROM vault_items WHERE user_id=?", (uid,)).fetchone()[0])
    mf = int(c.execute("SELECT COUNT(*) FROM vault_media WHERE user_id=?", (uid,)).fetchone()[0])
    return {"items": n, "bytes": item_bytes(c, uid), "media_bytes": media_bytes(c, uid), "media_files": mf,
            "last_seq": int(m["last_seq"]) if m else 0, "last_upload_at": m["last_upload_at"] if m else None}


def purge_user(c, uid: str) -> dict:
    """Delete every vault item and media file of a user. last_seq is kept so seq never goes backwards."""
    ni = c.execute("DELETE FROM vault_items WHERE user_id=?", (uid,)).rowcount
    nm = c.execute("DELETE FROM vault_media WHERE user_id=?", (uid,)).rowcount
    if valid_uid(uid):
        shutil.rmtree(VAULT_DIR / uid, ignore_errors=True)
    return {"deleted_items": ni, "deleted_media": nm}


# ------------------------------------------------------------------ PIN + object recovery (0.13.1)
# The server holds: scrypt(authToken) to check guesses, a random 32-byte secret S (released only after a correct
# authToken), the public salt/params, and an opaque blob = AES-GCM(wrapKey, MK). It never sees the PIN, the object,
# the master key or wrapKey. Its whole job is to rate-limit guesses (escalating lockout) and to guard S.
RECOVERY_SCRYPT = dict(n=2 ** 14, r=8, p=1, maxmem=64 * 1024 * 1024)
LOCK_LADDER = [(5, 60), (7, 600), (9, 3600), (12, 86400)]  # (fails reached, lock seconds)
PERMANENT_AT = 20  # fails -> locked until the owner unlocks from the server PC
PERMANENT_UNTIL = "9999-12-31T00:00:00.000000Z"
RECOVERY_MAX_BLOB = 8192
RECOVERY_MAX_PARAMS = 2048


def utcnow() -> datetime:
    """Tests patch this: lockouts never depend on real sleeps."""
    return datetime.now(timezone.utc)


def _b64_bytes(x, lo: int, hi: int) -> Optional[bytes]:
    """Strict base64 (standard or url-safe) of lo..hi decoded bytes, else None."""
    if not isinstance(x, str) or not x or len(x) > hi * 2 + 8:
        return None
    try:
        raw = decode_blob(x)
    except (ValueError, binascii.Error):
        return None
    return raw if lo <= len(raw) <= hi else None


def _scrypt_hash(token: bytes, salt: Optional[bytes] = None) -> str:
    salt = salt or secrets.token_bytes(16)
    return f"scrypt${salt.hex()}${hashlib.scrypt(token, salt=salt, **RECOVERY_SCRYPT).hex()}"


def _scrypt_check(token: bytes, stored: str) -> bool:
    try:
        _, salt, h = stored.split("$")
        got = hashlib.scrypt(token, salt=bytes.fromhex(salt), **RECOVERY_SCRYPT)
        return hmac.compare_digest(got, bytes.fromhex(h))
    except Exception:
        return False


def _proof_hash(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def lock_seconds_for(fails: int) -> Optional[int]:
    """Lock a wrong guess earns at this failure count: None = permanent, 0 = none. Only the exact thresholds lock
    (fail 6 after the 1 min lock is a free try, fail 7 earns 10 min, ...)."""
    if fails >= PERMANENT_AT:
        return None
    return dict(LOCK_LADDER).get(fails, 0)


def _lock_state(row, now: datetime) -> dict:
    lu = row["locked_until"]
    if lu == PERMANENT_UNTIL:
        return {"locked": True, "permanent": True, "retry_after": None}
    if lu:
        try:
            until = datetime.fromisoformat(lu.replace("Z", "+00:00"))
        except ValueError:
            return {"locked": False, "permanent": False, "retry_after": 0}
        left = (until - now).total_seconds()
        if left > 0:
            return {"locked": True, "permanent": False, "retry_after": int(-(-left // 1))}
    return {"locked": False, "permanent": False, "retry_after": 0}


def recovery_summary(c, uid: str) -> dict:
    """Flags only (admin stats / desktop): exists + locked."""
    r = c.execute("SELECT locked_until FROM vault_recovery WHERE user_id=?", (uid,)).fetchone()
    if r is None:
        return {"exists": False, "locked": False}
    return {"exists": True, "locked": _lock_state(r, utcnow())["locked"]}


async def _json_body(request: Request) -> Optional[dict]:
    try:
        b = await request.json()
    except Exception:
        return None
    return b if isinstance(b, dict) else None


def _bad(code: str, message: str) -> JSONResponse:
    return err(400, code, message)  # never echoes submitted values (they are secrets)


# ------------------------------------------------------------------------- user routes
class ItemIn(BaseModel):
    id: str
    blob: str


class ItemsBody(BaseModel):
    items: List[ItemIn]


_inflight: set = set()
_inflight_lock = threading.Lock()


def make_router(user_dep: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter(prefix="/api")

    # -------------------------------------------------------------- items
    @router.put("/vault/items")
    def put_items(body: ItemsBody, user: dict = Depends(user_dep)):
        uid = user["id"]
        if len(body.items) > MAX_ITEMS:
            return err(413, "too_many_items", f"at most {MAX_ITEMS} items per request", limit=MAX_ITEMS)
        final: dict = {}  # item_id -> bytes, last write wins inside one request
        order: list = []
        for it in body.items:
            if not ID_RE.match(it.id):
                return err(400, "bad_id", "item id must be 8-128 characters of A-Z a-z 0-9 _ -")
            try:
                raw = decode_blob(it.blob)
            except (ValueError, binascii.Error):
                return err(400, "bad_blob", "blob must be non-empty base64")
            if not raw:
                return err(400, "bad_blob", "blob must be non-empty base64")
            if len(raw) > MAX_ITEM_BYTES:
                return err(413, "item_too_large", f"one item may be at most {MAX_ITEM_BYTES} bytes",
                           limit=MAX_ITEM_BYTES)
            final[it.id] = raw
            order.append((it.id, raw))
        with lock, db() as c:
            row = c.execute("SELECT last_seq FROM vault_meta WHERE user_id=?", (uid,)).fetchone()
            seq = int(row["last_seq"]) if row else 0
            if not order:
                return {"accepted": 0, "seq_max": seq}
            old = 0
            for iid in final:
                r = c.execute("SELECT size FROM vault_items WHERE user_id=? AND item_id=?", (uid, iid)).fetchone()
                old += int(r["size"]) if r else 0
            delta = sum(len(v) for v in final.values()) - old
            if delta > 0:
                used = used_bytes(c, uid)
                if used + delta > VAULT_QUOTA:
                    return err(507, "quota_exceeded", "your backup storage quota on this server is full",
                               quota=VAULT_QUOTA, used=used)
            now = now_iso()
            for iid, raw in order:
                seq += 1
                c.execute("INSERT INTO vault_items(user_id,item_id,seq,size,received_at,blob) VALUES(?,?,?,?,?,?) "
                          "ON CONFLICT(user_id,item_id) DO UPDATE SET seq=excluded.seq, size=excluded.size, "
                          "received_at=excluded.received_at, blob=excluded.blob",
                          (uid, iid, seq, len(raw), now, raw))
            c.execute("INSERT INTO vault_meta(user_id,last_seq,last_upload_at) VALUES(?,?,?) "
                      "ON CONFLICT(user_id) DO UPDATE SET last_seq=excluded.last_seq, "
                      "last_upload_at=excluded.last_upload_at", (uid, seq, now))
        return {"accepted": len(order), "seq_max": seq}

    @router.get("/vault/changes")
    def changes(since: int = 0, limit: int = 200, user: dict = Depends(user_dep)):
        since = max(0, since)
        limit = min(200, max(1, limit))
        out, total, more = [], 0, False
        with db() as c:
            rows = c.execute("SELECT item_id, seq, blob FROM vault_items WHERE user_id=? AND seq>? "
                             "ORDER BY seq LIMIT ?", (user["id"], since, limit + 1)).fetchall()
        for i, r in enumerate(rows):
            if i >= limit or (out and total + len(r["blob"]) > CHANGES_BYTE_CAP):
                more = True
                break
            total += len(r["blob"])
            out.append({"id": r["item_id"], "seq": r["seq"], "blob": base64.b64encode(r["blob"]).decode("ascii")})
        return {"items": out, "next_seq": out[-1]["seq"] if out else since, "more": more}

    @router.get("/vault/stats")
    def stats(user: dict = Depends(user_dep)):
        with db() as c:
            s = stats_for(c, user["id"])
        return {"items": s["items"], "bytes": s["bytes"], "media_bytes": s["media_bytes"],
                "last_seq": s["last_seq"], "last_upload_at": s["last_upload_at"], "quota": VAULT_QUOTA}

    @router.delete("/vault")
    async def purge(request: Request, user: dict = Depends(user_dep)):
        try:
            body = await request.json()
        except Exception:
            body = None
        if not isinstance(body, dict) or body.get("confirm") != "PURGE":
            return err(400, "confirm_required", 'send {"confirm": "PURGE"} to delete your whole vault')
        with lock, db() as c:
            res = purge_user(c, user["id"])
        return {"ok": True, **res}

    # --------------------------------------------------------------- media
    def _bad_id():
        return err(400, "bad_id", "media id must be 8-128 characters of A-Z a-z 0-9 _ -")

    @router.put("/vault/media/{mid}")
    async def put_media(mid: str, request: Request, user: dict = Depends(user_dep)):
        if not ID_RE.match(mid):
            return _bad_id()
        uid = user["id"]
        cl = request.headers.get("content-length")
        cr = request.headers.get("content-range")
        if cr:
            m = re.fullmatch(r"\s*bytes\s+(\d+)-(\d+)/(\d+)\s*", cr)
            if not m:
                return err(400, "bad_range", "Content-Range must look like 'bytes 0-65535/200000'")
            start, end, total = int(m.group(1)), int(m.group(2)), int(m.group(3))
            if start > end or end >= total:
                return err(400, "bad_range", "Content-Range is inconsistent")
        else:
            if not cl or not cl.isdigit() or int(cl) == 0:
                return err(400, "length_required", "send Content-Length (or a Content-Range)")
            start, total = 0, int(cl)
            end = total - 1
        if total > MEDIA_MAX:
            return err(413, "too_large", f"one media file may be at most {MEDIA_MAX} bytes", limit=MEDIA_MAX)
        want = end - start + 1
        if cl and cl.isdigit() and int(cl) != want:
            return err(400, "length_mismatch", "body length does not match the range")
        with db() as c:
            used = used_bytes(c, uid, exclude_media=mid)
        if used + total > VAULT_QUOTA:
            return err(507, "quota_exceeded", "your backup storage quota on this server is full",
                       quota=VAULT_QUOTA, used=used)
        key = (uid, mid)
        with _inflight_lock:
            if key in _inflight:
                return err(409, "busy", "another upload of this file is running")
            _inflight.add(key)
        part = part_path(uid, mid)
        try:
            part.parent.mkdir(parents=True, exist_ok=True)
            sweep_partials(uid)
            have = part.stat().st_size if part.is_file() else 0
            if start != 0 and start != have:
                return err(409, "offset_mismatch", "resume at the 'received' offset", received=have)
            n = 0
            with open(part, "wb" if start == 0 else "ab") as f:
                async for chunk in request.stream():
                    n += len(chunk)
                    if n > want:
                        break
                    f.write(chunk)
            if n != want:
                with open(part, "r+b") as f:
                    f.truncate(start)  # a wrong-length chunk is thrown away; the earlier bytes stay
                return err(400, "length_mismatch", "body length does not match the range", received=start)
            if end + 1 < total:
                return {"ok": True, "received": end + 1, "complete": False}
            if part.stat().st_size != total:
                return err(400, "length_mismatch", "assembled size differs from the declared total")
            dest = media_path(uid, mid)
            with lock, db() as c:
                os.replace(part, dest)
                c.execute("INSERT INTO vault_media(user_id,id,bytes,created_at) VALUES(?,?,?,?) "
                          "ON CONFLICT(user_id,id) DO UPDATE SET bytes=excluded.bytes, created_at=excluded.created_at",
                          (uid, mid, total, now_iso()))
            return {"ok": True, "received": total, "complete": True, "bytes": total}
        finally:
            with _inflight_lock:
                _inflight.discard(key)

    @router.get("/vault/media/{mid}")
    @router.head("/vault/media/{mid}")
    def get_media(mid: str, request: Request, user: dict = Depends(user_dep)):
        if not ID_RE.match(mid):
            return err(404, "not_found", "media not found")
        uid = user["id"]
        with db() as c:
            r = c.execute("SELECT bytes FROM vault_media WHERE user_id=? AND id=?", (uid, mid)).fetchone()
        if r is not None and media_path(uid, mid).is_file():
            resp = _media.serve(request, media_path(uid, mid), "application/octet-stream")
            resp.headers["X-Vault-Complete"] = "1"
            resp.headers["X-Vault-Received"] = str(r["bytes"])
            return resp
        p = part_path(uid, mid)
        if request.method == "HEAD" and p.is_file():  # resumable upload state; GET of a partial is a 404
            return Response(status_code=200, headers={"X-Vault-Complete": "0",
                                                      "X-Vault-Received": str(p.stat().st_size),
                                                      "Cache-Control": "private, no-store"})
        return err(404, "not_found", "media not found")

    @router.delete("/vault/media/{mid}")
    def delete_media(mid: str, user: dict = Depends(user_dep)):
        if not ID_RE.match(mid):
            return {"ok": True}
        uid = user["id"]
        with lock, db() as c:
            c.execute("DELETE FROM vault_media WHERE user_id=? AND id=?", (uid, mid))
        for p in (media_path(uid, mid), part_path(uid, mid)):
            try:
                p.unlink()
            except OSError:
                pass
        return {"ok": True}

    # ------------------------------------------------------- PIN + object recovery (0.13.1)
    @router.put("/vault/recovery")
    async def recovery_put(request: Request, user: dict = Depends(user_dep)):
        uid = user["id"]
        b = await _json_body(request)
        if b is None:
            return _bad("bad_body", "send a JSON object")
        salt = _b64_bytes(b.get("salt"), 8, 64)
        auth = _b64_bytes(b.get("authToken"), 16, 128)
        blob = _b64_bytes(b.get("blob"), 1, RECOVERY_MAX_BLOB)
        params = b.get("params")
        if salt is None or auth is None or blob is None:
            return _bad("bad_body", "salt (8-64 bytes), authToken (16-128 bytes) and blob are required base64")
        if not isinstance(params, dict) or len(json.dumps(params)) > RECOVERY_MAX_PARAMS:
            return _bad("bad_params", "params must be a small JSON object")
        secret_in = b.get("secret")
        S = _b64_bytes(secret_in, 32, 32) if secret_in is not None else secrets.token_bytes(32)
        if S is None:
            return _bad("bad_secret", "secret must be exactly 32 bytes of base64 (or omit it)")
        proof_new = None
        if b.get("new_proof") is not None:
            proof_new = _b64_bytes(b.get("new_proof"), 16, 128)
            if proof_new is None:
                return _bad("bad_proof", "new_proof must be 16-128 bytes of base64")
        pr = _b64_bytes(b.get("proof"), 16, 128)
        now = now_iso()
        with lock, db() as c:
            row = c.execute("SELECT proof_hash, version FROM vault_recovery WHERE user_id=?", (uid,)).fetchone()
            if row is None:
                if pr is None:
                    return _bad("proof_required", "proof (16-128 bytes of base64) is required to create a package")
                c.execute("INSERT INTO vault_recovery(user_id,auth_hash,salt,params,server_secret,blob,proof_hash,"
                          "version,fails,locked_until,updated_at) VALUES(?,?,?,?,?,?,?,?,0,NULL,?)",
                          (uid, _scrypt_hash(auth), b["salt"], json.dumps(params, separators=(",", ":")),
                           base64.b64encode(S).decode(), blob, _proof_hash(pr), 1, now))
                ver = 1
            else:
                if pr is None or not hmac.compare_digest(_proof_hash(pr), row["proof_hash"]):
                    return err(403, "bad_proof", "a package already exists; replacing it needs the proof from a "
                               "phone that holds the key")
                ver = int(row["version"]) + 1
                c.execute("UPDATE vault_recovery SET auth_hash=?, salt=?, params=?, server_secret=?, blob=?, "
                          "proof_hash=?, version=?, fails=0, locked_until=NULL, updated_at=? WHERE user_id=?",
                          (_scrypt_hash(auth), b["salt"], json.dumps(params, separators=(",", ":")),
                           base64.b64encode(S).decode(), blob,
                           _proof_hash(proof_new) if proof_new else row["proof_hash"], ver, now, uid))
        out = {"version": ver}
        if secret_in is None:
            out["secret"] = base64.b64encode(S).decode()  # server-chosen S: the phone must re-wrap and replace
        return out

    @router.post("/vault/recovery/unlock")
    async def recovery_unlock(request: Request, user: dict = Depends(user_dep)):
        uid = user["id"]
        b = await _json_body(request)
        tok = _b64_bytes(b.get("authToken"), 16, 128) if b else None
        if tok is None:
            return _bad("bad_body", "authToken (16-128 bytes of base64) is required")
        with lock, db() as c:  # one guess at a time: the fail counter can never be raced
            row = c.execute("SELECT * FROM vault_recovery WHERE user_id=?", (uid,)).fetchone()
            if row is None:
                return err(404, "no_recovery", "no recovery package exists for this account")
            now = utcnow()
            st = _lock_state(row, now)
            if st["locked"]:
                return err(429, "locked", "too many wrong tries; unlocking is paused", retry_after=st["retry_after"],
                           permanent=st["permanent"], fails=int(row["fails"]))
            if _scrypt_check(tok, row["auth_hash"]):
                c.execute("UPDATE vault_recovery SET fails=0, locked_until=NULL WHERE user_id=?", (uid,))
                return {"salt": row["salt"], "params": json.loads(row["params"]),
                        "blob": base64.b64encode(row["blob"]).decode(), "secret": row["server_secret"],
                        "version": int(row["version"])}
            fails = int(row["fails"]) + 1
            sec = lock_seconds_for(fails)
            if sec is None:
                until, retry = PERMANENT_UNTIL, None
            elif sec:
                until, retry = _iso(now + timedelta(seconds=sec)), sec
            else:
                until, retry = None, 0
            c.execute("UPDATE vault_recovery SET fails=?, locked_until=? WHERE user_id=?", (fails, until, uid))
        # identical answer whether the PIN or the object was the wrong part
        return err(401, "wrong_pin", "that PIN and object do not match", fails=fails, retry_after=retry,
                   permanent=sec is None)

    @router.get("/vault/recovery/status")
    def recovery_status(user: dict = Depends(user_dep)):
        with db() as c:
            row = c.execute("SELECT version, fails, locked_until, salt, params FROM vault_recovery WHERE user_id=?",
                            (user["id"],)).fetchone()
        if row is None:
            return {"exists": False, "version": 0, "locked_until": None, "fails": 0, "retry_after": 0,
                    "permanent": False}
        st = _lock_state(row, utcnow())
        return {"exists": True, "version": int(row["version"]), "fails": int(row["fails"]),
                "salt": row["salt"], "params": json.loads(row["params"]),  # public KDF inputs, needed before unlock
                "locked_until": row["locked_until"] if st["locked"] else None,
                "retry_after": st["retry_after"] if st["locked"] else 0, "permanent": st["permanent"]}

    @router.delete("/vault/recovery")
    async def recovery_delete(request: Request, user: dict = Depends(user_dep)):
        b = await _json_body(request)
        pr = _b64_bytes(b.get("proof"), 16, 128) if b else None
        with lock, db() as c:
            row = c.execute("SELECT proof_hash FROM vault_recovery WHERE user_id=?", (user["id"],)).fetchone()
            if row is None:
                return err(404, "no_recovery", "no recovery package exists for this account")
            if pr is None or not hmac.compare_digest(_proof_hash(pr), row["proof_hash"]):
                return err(403, "bad_proof", "deleting the package needs the proof from a phone that holds the key")
            c.execute("DELETE FROM vault_recovery WHERE user_id=?", (user["id"],))
        return {"ok": True}

    # ------------------------------------------------------------- devices
    @router.get("/devices")
    def devices(user: dict = Depends(user_dep)):
        with db() as c:
            return {"devices": list_devices(c, now_iso(), uid=user["id"], current=user.get("device_id"))}

    @router.delete("/devices/{did}")
    def sign_out(did: str, user: dict = Depends(user_dep)):
        with lock, db() as c:
            r = c.execute("SELECT id FROM devices WHERE id=? AND user_id=?", (did, user["id"])).fetchone()
            if r is None:
                return err(404, "not_found", "no such device")
            c.execute("UPDATE devices SET revoked_at=? WHERE id=? AND revoked_at IS NULL", (now_iso(), did))
        return {"ok": True}

    return router


# -------------------------------------------------------------------------- admin routes
class PurgeBody(BaseModel):
    confirm: str = ""


def make_admin_router(guard: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter(prefix="/admin", dependencies=[Depends(guard)])

    @router.get("/devices")
    def admin_devices(user: Optional[str] = None, include_revoked: bool = False):
        with db() as c:
            uid = None
            if user:
                r = c.execute("SELECT id FROM users WHERE id=? OR username=?", (user, user.strip().lower())).fetchone()
                if r is None:
                    return err(404, "not_found", "no such user")
                uid = r["id"]
            return {"devices": list_devices(c, now_iso(), uid=uid, include_revoked=include_revoked, admin=True)}

    @router.post("/devices/{did}/revoke")
    def admin_revoke(did: str):
        with lock, db() as c:
            if c.execute("SELECT 1 FROM devices WHERE id=?", (did,)).fetchone() is None:
                return err(404, "not_found", "no such device")
            c.execute("UPDATE devices SET revoked_at=? WHERE id=? AND revoked_at IS NULL", (now_iso(), did))
        return {"ok": True}

    @router.get("/vault/stats")
    def admin_stats():
        """Counts and sizes per user. The server holds no key, so there is nothing else it could report."""
        users, tot = [], {"items": 0, "bytes": 0, "media_bytes": 0, "media_files": 0}
        with db() as c:
            for u in c.execute("SELECT id, username FROM users ORDER BY created_at").fetchall():
                s = stats_for(c, u["id"])
                nd = c.execute("SELECT COUNT(*) FROM devices WHERE user_id=? AND revoked_at IS NULL",
                               (u["id"],)).fetchone()[0]
                users.append({"user_id": u["id"], "username": u["username"], **s, "devices": nd,
                              "recovery": recovery_summary(c, u["id"])})
                for k in tot:
                    tot[k] += s[k]
        return {"users": users, "total": tot, "quota": VAULT_QUOTA}

    @router.post("/vault/{user_id}/recovery/unlock")
    def admin_recovery_unlock(user_id: str):
        """The owner clears a lockout (including the permanent one) from the server PC."""
        with lock, db() as c:
            r = c.execute("SELECT id FROM users WHERE id=? OR username=?",
                          (user_id, user_id.strip().lower())).fetchone()
            if r is None:
                return err(404, "not_found", "no such user")
            n = c.execute("UPDATE vault_recovery SET fails=0, locked_until=NULL WHERE user_id=?", (r["id"],)).rowcount
        if not n:
            return err(404, "no_recovery", "this user has no recovery package")
        return {"ok": True}

    @router.post("/vault/{user_id}/purge")
    def admin_purge(user_id: str, body: PurgeBody):
        if body.confirm != "PURGE":
            return err(400, "confirm_required", 'send {"confirm": "PURGE"}')
        with lock, db() as c:
            if c.execute("SELECT 1 FROM users WHERE id=?", (user_id,)).fetchone() is None:
                return err(404, "not_found", "no such user")
            res = purge_user(c, user_id)
        return {"ok": True, **res}

    return router
