"""GymBuddy media storage (photos, voice notes, videos): streaming upload to disk, ranged download,
delete, size limits and a per-user quota.

Files live in <data>/media/<user_id>/<id>. Every lookup is scoped by the authenticated user_id and
ids are validated as uuid-like (hex digits and dashes only) before they ever touch a path, so a
user can never read another user's file and path traversal is impossible."""
import json
import os
import re
import secrets
from pathlib import Path
from typing import Callable, Optional

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import JSONResponse, Response, StreamingResponse

import mcp_tools as T

MEDIA_DIR = T.DATA / "media"
LIMITS = {"photo": 8 * 1024 * 1024, "voice": 15 * 1024 * 1024, "video": 80 * 1024 * 1024}
MIME_PREFIX = {"photo": "image/", "voice": "audio/", "video": "video/"}
USER_QUOTA = int(os.environ.get("GYMBUDDY_MEDIA_QUOTA") or 2 * 1024 ** 3)
CHUNK = 256 * 1024
_UID_RE = re.compile(r"^[0-9a-f]{32}$")
_MIME_RE = re.compile(r"^[a-z0-9][a-z0-9!#$&^_.+-]{0,60}/[a-z0-9][a-z0-9!#$&^_.+-]{0,60}$")


def valid_id(x: str) -> bool:
    return isinstance(x, str) and bool(T.MEDIA_ID_RE.match(x))


def valid_uid(x: str) -> bool:
    return isinstance(x, str) and bool(_UID_RE.match(x))


def path_for(uid: str, mid: str) -> Path:
    """Path of a media file. Both parts must already be validated; asserted again defensively."""
    if not valid_uid(uid) or not valid_id(mid):
        raise HTTPException(400, "invalid id")
    p = (MEDIA_DIR / uid / mid.lower()).resolve()
    if MEDIA_DIR.resolve() not in p.parents:
        raise HTTPException(400, "invalid id")
    return p


def total_bytes(c, uid: Optional[str] = None, exclude: Optional[str] = None) -> int:
    q, a = "SELECT COALESCE(SUM(bytes),0) FROM media WHERE 1=1", []
    if uid is not None:
        q += " AND user_id=?"
        a.append(uid)
    if exclude is not None:
        q += " AND id!=?"
        a.append(exclude)
    return int(c.execute(q, a).fetchone()[0])


def _parse_range(header: str, size: int):
    """-> (start, end) inclusive, None for 'serve everything', or raises ValueError if unsatisfiable."""
    m = re.fullmatch(r"\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*", header or "")
    if not m or (not m.group(1) and not m.group(2)):
        return None  # malformed or multi-range: ignore and serve the whole file
    if m.group(1):
        a = int(m.group(1))
        b = int(m.group(2)) if m.group(2) else size - 1
        b = min(b, size - 1)
        if a >= size or a > b:
            raise ValueError
        return a, b
    n = int(m.group(2))  # suffix range: last n bytes
    if n == 0 or size == 0:
        raise ValueError
    return max(0, size - n), size - 1


def serve(request: Request, path: Path, mime: str) -> Response:
    """File response with Content-Type and single-range support."""
    try:
        size = path.stat().st_size
    except OSError:
        raise HTTPException(404, "media not found")
    if not _MIME_RE.match((mime or "").lower()):
        mime = "application/octet-stream"
    headers = {"Accept-Ranges": "bytes", "X-Content-Type-Options": "nosniff", "Cache-Control": "private, no-store",
               "Content-Security-Policy": "default-src 'none'; sandbox"}
    start, end, status = 0, size - 1, 200
    rng = request.headers.get("range")
    if rng:
        try:
            r = _parse_range(rng, size)
        except ValueError:
            return Response(status_code=416, headers={**headers, "Content-Range": f"bytes */{size}"})
        if r:
            start, end, status = r[0], r[1], 206
            headers["Content-Range"] = f"bytes {start}-{end}/{size}"
    length = end - start + 1 if size else 0
    headers["Content-Length"] = str(length)

    def gen():
        left = length
        with open(path, "rb") as f:
            f.seek(start)
            while left > 0:
                buf = f.read(min(CHUNK, left))
                if not buf:
                    break
                left -= len(buf)
                yield buf

    if request.method == "HEAD":
        return Response(status_code=status, headers=headers, media_type=mime)
    return StreamingResponse(gen(), status_code=status, headers=headers, media_type=mime)


def _err(status: int, code: str, message: str, **extra) -> JSONResponse:
    return JSONResponse({"error": code, "message": message, **extra}, status_code=status)


# ------------------------------------------------------------------ purge (v0.7.3)
PURGE_TABLES = ("notes", "workouts", "routines", "gyms", "day_marks", "food", "machines", "exercise_defs")


def _feedback_media(c, uids) -> set:
    """{(user_id, media id)} referenced by feedback rows (kept by a purge)."""
    q, a = "SELECT user_id, voice FROM feedback", []
    if uids is not None:
        q += " WHERE user_id IN (%s)" % ",".join("?" * len(uids))
        a = list(uids)
    keep = set()
    for r in c.execute(q, a):
        try:
            refs = json.loads(r["voice"] or "[]")
        except ValueError:
            continue
        for x in refs if isinstance(refs, list) else []:
            if isinstance(x, dict) and valid_id(x.get("id")):
                keep.add((r["user_id"], x["id"].lower()))
    return keep


def _where(uids):
    if uids is None:
        return "", []
    return " WHERE user_id IN (%s)" % ",".join("?" * len(uids)), list(uids)


def _media_victims(c, uids):
    """-> ([(user_id, id)] media rows not referenced by feedback, keep set)."""
    w, a = _where(uids)
    keep = _feedback_media(c, uids)
    rows = [(r[0], r[1]) for r in c.execute("SELECT user_id, id FROM media" + w, a)]
    return [x for x in rows if x not in keep], keep


def _victim_files(uids, victims, keep) -> set:
    """Files on disk a purge removes: unreferenced files in the affected users' media folders."""
    dirs = {u for u, _ in victims}
    if uids is not None:
        dirs |= set(uids)
    elif MEDIA_DIR.is_dir():
        dirs |= {p.name for p in MEDIA_DIR.iterdir() if p.is_dir()}
    files = set()
    for u in dirs:
        d = MEDIA_DIR / u
        if valid_uid(u) and d.is_dir():
            files |= {(u, p.name) for p in d.iterdir() if p.is_file() and (u, p.name) not in keep}
    return files


def purge_preview(c, uids=None) -> dict:
    """What purge() would delete. uids None = every user."""
    w, a = _where(uids)
    counts = {t: c.execute("SELECT COUNT(*) FROM " + t + w, a).fetchone()[0] for t in PURGE_TABLES}
    victims, keep = _media_victims(c, uids)
    counts["media"] = len(victims)
    return {"counts": counts, "media_files": len(_victim_files(uids, victims, keep))}


def purge(c, uids=None) -> dict:
    """Hard-delete the synced data of the given users (None = all): notes, workouts, routines, gyms,
    day_marks, food, machines, exercise_defs and every media row/file NOT referenced by feedback. Keeps users, tokens, feedback
    (+ its voice media) and the anonymous product database. No backup is made. Caller holds the DB lock."""
    w, a = _where(uids)
    victims, keep = _media_victims(c, uids)
    files = _victim_files(uids, victims, keep)
    deleted = {}
    for t in PURGE_TABLES:
        deleted[t] = c.execute("DELETE FROM " + t + w, a).rowcount
    for u, i in victims:
        c.execute("DELETE FROM media WHERE user_id=? AND id=?", (u, i))
    deleted["media"] = len(victims)
    n = 0
    for u, name in files:
        try:
            (MEDIA_DIR / u / name).unlink()
            n += 1
        except OSError:
            pass
    return {"deleted": deleted, "media_files": n}


def make_router(user_dep: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter(prefix="/api/media")

    @router.put("/{mid}")
    async def put_media(mid: str, kind: str, request: Request, purpose: Optional[str] = None, user: dict = Depends(user_dep)):
        if purpose != "feedback":  # v0.7.3: check-in media is local only; only feedback voice notes upload
            return _err(403, "media_is_local_only", "media stays on the phone; only feedback attachments upload")
        if not valid_id(mid):
            return _err(400, "bad_id", "media id must be uuid-like")
        if kind not in LIMITS:
            return _err(400, "bad_kind", "kind must be photo, voice or video")
        mime = (request.headers.get("content-type") or "").split(";")[0].strip().lower()
        if not _MIME_RE.match(mime) or not mime.startswith(MIME_PREFIX[kind]):
            return _err(415, "bad_mime", f"Content-Type for {kind} must start with {MIME_PREFIX[kind]}")
        limit = LIMITS[kind]
        cl = request.headers.get("content-length")
        if cl and cl.isdigit() and int(cl) > limit:
            return _err(413, "too_large", f"{kind} limit is {limit} bytes", limit=limit)
        uid, mid = user["id"], mid.lower()
        with db() as c:
            used = total_bytes(c, uid, exclude=mid)
        if cl and cl.isdigit() and used + int(cl) > USER_QUOTA:
            return _err(507, "quota_exceeded", "per-user media quota exceeded", quota=USER_QUOTA, used=used)
        dest = path_for(uid, mid)
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = dest.parent / f".{mid}.{secrets.token_hex(4)}.part"
        n = 0
        try:
            with open(tmp, "wb") as f:
                async for chunk in request.stream():
                    n += len(chunk)
                    if n > limit:
                        raise _Abort(_err(413, "too_large", f"{kind} limit is {limit} bytes", limit=limit))
                    if used + n > USER_QUOTA:
                        raise _Abort(_err(507, "quota_exceeded", "per-user media quota exceeded",
                                          quota=USER_QUOTA, used=used))
                    f.write(chunk)
            if n == 0:
                raise _Abort(_err(400, "empty", "empty body"))
            with lock, db() as c:
                os.replace(tmp, dest)  # idempotent by id: same id replaces the previous file
                c.execute("INSERT INTO media(user_id,id,kind,mime,bytes,created_at) VALUES(?,?,?,?,?,?) "
                          "ON CONFLICT(user_id,id) DO UPDATE SET kind=excluded.kind, mime=excluded.mime, "
                          "bytes=excluded.bytes", (uid, mid, kind, mime, n, now_iso()))
        except _Abort as a:
            return a.resp
        finally:
            try:
                tmp.unlink()
            except OSError:
                pass
        return {"ok": True, "bytes": n}

    def _own(mid: str, uid: str):
        if not valid_id(mid):
            raise HTTPException(404, "media not found")
        with db() as c:
            r = c.execute("SELECT mime FROM media WHERE user_id=? AND id=?", (uid, mid.lower())).fetchone()
        if r is None:
            raise HTTPException(404, "media not found")
        return path_for(uid, mid), r["mime"]

    @router.get("/{mid}")
    @router.head("/{mid}")
    def get_media(mid: str, request: Request, user: dict = Depends(user_dep)):
        p, mime = _own(mid, user["id"])
        return serve(request, p, mime)

    @router.delete("/{mid}")
    def delete_media(mid: str, user: dict = Depends(user_dep)):
        if not valid_id(mid):
            return {"ok": True}
        uid, mid = user["id"], mid.lower()
        with lock, db() as c:
            c.execute("DELETE FROM media WHERE user_id=? AND id=?", (uid, mid))
        try:
            path_for(uid, mid).unlink()
        except OSError:
            pass
        return {"ok": True}

    return router


class _Abort(Exception):
    def __init__(self, resp: Response):
        self.resp = resp
