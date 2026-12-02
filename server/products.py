"""GymBuddy shared ANONYMOUS product database (v0.6.1; analysis states, status and seen counters v0.13.0).

Table `products` + files <data>/products/<barcode>/<role>.<ext>. Nothing here ever stores who contributed
what: no user id, device id, IP, username, diary data or per-user history. The only per-user data is three
COUNTERS on the users table (contrib_products, contrib_photos, last_contrib_at), bumped only when the server
accepts NEW information (a created product, a previously empty field filled, an empty photo slot filled).
Users can never overwrite existing non-empty data; only the admin can."""
import collections
import os
import re
import secrets
import threading
import time
from typing import Callable, Optional

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import JSONResponse, Response

import mcp_tools as T

PRODUCTS_DIR = T.PRODUCTS_DIR
ROLES = T.PRODUCT_ROLES
PHOTO_MAX = 8 * 1024 * 1024
RATE_LIMIT = 120          # product writes per user per hour
RATE_WINDOW_S = 3600
import label_parse as LP
import product_rules as PR
from product_rules import (BadInput, NUTRIENT_KEYS, NUTRIENT_COL, NUTRIENT_MAX, TEXT_LIMITS, SERVING_MAX, SOURCES,  # noqa: F401
                           BARCODE_RE, PRODUCTS_DDL, STATES, clean_product, valid_barcode)

USER_CONTRIB_COLS = (("contrib_products", "INTEGER NOT NULL DEFAULT 0"),
                     ("contrib_photos", "INTEGER NOT NULL DEFAULT 0"),
                     ("last_contrib_at", "TEXT"))

_EXT = {"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp"}
_MIME = {v: k for k, v in _EXT.items()}
_rate: dict = {}   # user id -> deque of monotonic times (memory only, never persisted)
_rate_lock = threading.Lock()


# --------------------------------------------------------------- validation
def sniff_image(data: bytes) -> Optional[str]:
    """MIME from magic bytes only (the Content-Type header is ignored)."""
    if data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


def product_dict(r, admin: bool = False) -> dict:
    d = T.product_dict(r, T.photo_flags(r["barcode"]))
    if admin:
        d["created_at"], d["updated_at"] = r["created_at"], r["updated_at"]
        d["seen_count"], d["analysed_at"] = r["seen_count"], r["analysed_at"]
    return d


# ------------------------------------------------------------------- files
def photo_file(barcode: str, role: str):
    """Existing photo path for a slot or None. Barcode/role must already be validated."""
    d = PRODUCTS_DIR / barcode
    for ext in _MIME:
        p = d / f"{role}.{ext}"
        if p.is_file():
            return p
    return None


def _remove_photo(barcode: str, role: str) -> bool:
    n = False
    for ext in _MIME:
        try:
            (PRODUCTS_DIR / barcode / f"{role}.{ext}").unlink()
            n = True
        except OSError:
            pass
    return n


def count_photos() -> int:
    n = 0
    if PRODUCTS_DIR.is_dir():
        for d in PRODUCTS_DIR.iterdir():
            if d.is_dir() and valid_barcode(d.name):
                n += sum(1 for r in ROLES if photo_file(d.name, r))
    return n


def _photo_response(path, request: Optional[Request] = None) -> Response:
    ext = path.suffix.lstrip(".")
    return Response(path.read_bytes(), media_type=_MIME.get(ext, "application/octet-stream"),
                    headers={"X-Content-Type-Options": "nosniff", "Cache-Control": "private, no-store",
                             "Content-Security-Policy": "default-src 'none'; sandbox"})


async def read_body(request: Request):
    """Stream the raw body with the 8 MB cap -> (bytes, None) or (None, error JSONResponse)."""
    cl = request.headers.get("content-length")
    if cl and cl.isdigit() and int(cl) > PHOTO_MAX:
        return None, JSONResponse({"accepted": False, "reason": "too_large", "limit": PHOTO_MAX}, status_code=413)
    buf = bytearray()
    async for chunk in request.stream():
        buf += chunk
        if len(buf) > PHOTO_MAX:
            return None, JSONResponse({"accepted": False, "reason": "too_large", "limit": PHOTO_MAX},
                                      status_code=413)
    return bytes(buf), None


def _bad_image() -> JSONResponse:
    return JSONResponse({"accepted": False, "reason": "not_an_image",
                         "message": "photo must be a JPEG, PNG or WebP image"}, status_code=415)


def store_photo(barcode: str, role: str, data: bytes, mime: str, replace: bool) -> bool:
    """Write a photo atomically. Caller holds the lock. Without `replace`, False when the slot is filled."""
    if not replace and photo_file(barcode, role):
        return False
    d = PRODUCTS_DIR / barcode
    d.mkdir(parents=True, exist_ok=True)
    tmp = d / f".{role}.{secrets.token_hex(4)}.part"
    try:
        tmp.write_bytes(data)
        _remove_photo(barcode, role)
        os.replace(tmp, d / f"{role}.{_EXT[mime]}")
    finally:
        try:
            tmp.unlink()
        except OSError:
            pass
    return True


def rate_check(uid: str, bucket: str = "", limit: int = RATE_LIMIT) -> None:
    """Per-user in-memory rate limit (never persisted). `bucket` separates status/seen from product writes."""
    now = time.monotonic()
    key = uid + ":" + bucket if bucket else uid
    with _rate_lock:
        q = _rate.setdefault(key, collections.deque())
        while q and now - q[0] > RATE_WINDOW_S:
            q.popleft()
        if len(q) >= limit:
            raise HTTPException(429, "too many product requests, try again later",
                                headers={"Retry-After": str(int(RATE_WINDOW_S - (now - q[0])) + 1)})
        q.append(now)


def _bump(c, uid: str, ts: str, products: int = 0, photos: int = 0) -> None:
    c.execute("UPDATE users SET contrib_products=contrib_products+?, contrib_photos=contrib_photos+?, "
              "last_contrib_at=? WHERE id=?", (products, photos, ts, uid))


_is_nutrition_empty = PR.nutrition_empty


# ------------------------------------------------------- barcode spellings (F1.2)
# There is NO normalisation of barcodes anywhere on the server: a barcode is stored exactly as the phone sent it
# (8-14 digits). Scanners report an EAN-13 that starts with 0 as a 12-digit UPC-A, so the same product could be
# stored twice under two spellings. Lookups therefore fall back to the GS1-valid equivalent spelling (UPC-A <->
# EAN-13 with a leading 0, both check digits verified); nothing is ever renamed. (The F1.0 case 034340570480 vs
# 8906144570480 is NOT this: both are valid but different numbers, a mis-scan; the label job flags it instead.)
def resolve_barcode(c, barcode: str) -> str:
    """The stored spelling of `barcode`: itself when a product exists under it, else its GS1 equivalent when THAT
    exists, else `barcode` unchanged."""
    if c.execute("SELECT 1 FROM products WHERE barcode=?", (barcode,)).fetchone() is not None:
        return barcode
    eq = LP.gs1_equivalent(barcode)
    if eq and c.execute("SELECT 1 FROM products WHERE barcode=?", (eq,)).fetchone() is not None:
        return eq
    return barcode


def _labels_hook(barcode: str, role: str) -> None:
    """F1.2: queue a label job after an upload when labels.auto_queue is on (off by default). Never raises."""
    try:
        import labels
        labels.on_photo_stored(barcode, role)
    except Exception:
        pass
STATUS_MAX = 50           # barcodes per POST /api/products/status
STATUS_LIMIT = 240        # status calls per user per hour
SEEN_MAX_COUNT = 1000     # largest increment per barcode per request
SEEN_MAX_KEYS = 500       # barcodes per POST /api/products/seen
SEEN_LIMIT = 60           # seen calls per user per hour
FILL_FIELDS = ("name", "brand", "quantity", "serving_size_g", "ingredients_text", "name_te", "ingredients_te",
               "preservatives_text")


# -------------------------------------------------------------- phone router
def make_router(user_dep: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter(prefix="/api/products")

    def _bc(barcode: str):
        if not valid_barcode(barcode):
            raise HTTPException(400, "barcode must be 8-14 digits")

    def _role(role: str):
        if role not in ROLES:
            raise HTTPException(400, "role must be nutrition, ingredients or product")

    @router.post("")
    async def post_product(request: Request, user: dict = Depends(user_dep)):
        rate_check(user["id"])
        try:
            body = await request.json()
        except ValueError:
            return JSONResponse({"error": "bad_request", "message": "body must be JSON"}, status_code=400)
        try:
            if not isinstance(body, dict):
                raise BadInput("body must be a JSON object")
            bc = body.get("barcode")
            if not valid_barcode(bc):
                raise BadInput("barcode must be 8-14 digits")
            new = clean_product(body)
        except BadInput as e:
            return JSONResponse({"error": "bad_request", "message": str(e)}, status_code=400)
        ts = now_iso()
        with lock, db() as c:
            bc = resolve_barcode(c, bc)  # an existing equivalent GS1 spelling is the same product
            cur = c.execute("SELECT * FROM products WHERE barcode=?", (bc,)).fetchone()
            if cur is None:
                if not new.get("name"):
                    return JSONResponse({"error": "bad_request", "message": "name is required"}, status_code=400)
                cols = ["barcode", "created_at", "updated_at"] + list(new)
                c.execute(f"INSERT INTO products({','.join(cols)}) VALUES({','.join('?' * len(cols))})",
                          [bc, ts, ts] + list(new.values()))
                added = sum(1 for f in FILL_FIELDS if new.get(f) is not None)
                added += any(new[col] is not None for col in NUTRIENT_COL.values())
                PR.auto_state(c, bc, any(photo_file(bc, r) for r in ROLES))
                _bump(c, user["id"], ts, products=1)
                return {"created": True, "fields_added": added, "counted": 1}
            # existing product: fill only what is empty; never overwrite
            upd, added = {}, 0
            for f in FILL_FIELDS:
                if (cur[f] is None or cur[f] == "") and new.get(f) is not None:
                    upd[f] = new[f]
                    added += 1
            if _is_nutrition_empty(cur) and any(new[col] is not None for col in NUTRIENT_COL.values()):
                for col in NUTRIENT_COL.values():
                    if new[col] is not None:
                        upd[col] = new[col]
                added += 1
            if not added:
                return {"created": False, "fields_added": 0, "counted": 0}
            sets = ",".join(f"{k}=?" for k in upd)
            c.execute(f"UPDATE products SET {sets}, updated_at=? WHERE barcode=?", list(upd.values()) + [ts, bc])
            PR.auto_state(c, bc, any(photo_file(bc, r) for r in ROLES))
            _bump(c, user["id"], ts, products=1)  # once per request at most
            return {"created": False, "fields_added": added, "counted": 1}

    @router.post("/status")
    async def status(request: Request, user: dict = Depends(user_dep)):
        """Batch analysis status. Ready products come back whole (with nutrients); every other barcode as
        {barcode, analysis_state} (+ analysis_note while needs_photo). Unknown barcodes: analysis_state 'unknown'.
        Nothing about the caller is stored."""
        rate_check(user["id"], "status", STATUS_LIMIT)
        try:
            body = await request.json()
        except ValueError:
            return JSONResponse({"error": "bad_request", "message": "body must be JSON"}, status_code=400)
        bcs = body.get("barcodes") if isinstance(body, dict) else None
        if not isinstance(bcs, list):
            return JSONResponse({"error": "bad_request", "message": "barcodes must be a list"}, status_code=400)
        if len(bcs) > STATUS_MAX:
            return JSONResponse({"error": "bad_request", "message": f"at most {STATUS_MAX} barcodes per request"},
                                status_code=400)
        if not all(valid_barcode(b) for b in bcs):
            return JSONResponse({"error": "bad_request", "message": "every barcode must be 8-14 digits"},
                                status_code=400)
        order = list(dict.fromkeys(bcs))
        rows = {}
        with db() as c:
            for b in order:
                r = c.execute("SELECT * FROM products WHERE barcode=?", (resolve_barcode(c, b),)).fetchone()
                if r is not None:
                    rows[b] = r
        items = []
        for b in order:
            r = rows.get(b)
            if r is None:
                items.append({"barcode": b, "analysis_state": "unknown"})
            elif r["analysis_state"] == "ready":
                it = product_dict(r)
                if it["barcode"] != b:  # found under the other GS1 spelling: answer with the one asked for
                    it["barcode"], it["stored_barcode"] = b, r["barcode"]
                items.append(it)
            else:
                it = {"barcode": b, "analysis_state": r["analysis_state"]}
                if r["analysis_state"] == "needs_photo":
                    it["analysis_note"] = r["analysis_note"]
                items.append(it)
        return {"items": items}

    @router.post("/seen")
    async def seen(request: Request, user: dict = Depends(user_dep)):
        """Anonymous popularity counters: seen_count += n per barcode. No user, no time, no per-user rows."""
        rate_check(user["id"], "seen", SEEN_LIMIT)
        try:
            body = await request.json()
        except ValueError:
            return JSONResponse({"error": "bad_request", "message": "body must be JSON"}, status_code=400)
        counts = body.get("counts") if isinstance(body, dict) else None
        if not isinstance(counts, dict) or len(counts) > SEEN_MAX_KEYS:
            return JSONResponse({"error": "bad_request",
                                 "message": f"counts must be an object of at most {SEEN_MAX_KEYS} barcodes"},
                                status_code=400)
        for b, n in counts.items():
            if not valid_barcode(b) or isinstance(n, bool) or not isinstance(n, int) or not 0 <= n <= SEEN_MAX_COUNT:
                return JSONResponse({"error": "bad_request", "message":
                                     f"each count must be a whole number 0-{SEEN_MAX_COUNT} for a valid barcode"},
                                    status_code=400)
        updated = 0
        with lock, db() as c:
            for b, n in counts.items():
                if n:
                    updated += c.execute("UPDATE products SET seen_count=seen_count+? WHERE barcode=?",
                                         (n, b)).rowcount
        return {"updated": updated, "ignored": len(counts) - updated}

    @router.get("/{barcode}")
    def get_product(barcode: str, user: dict = Depends(user_dep)):
        _bc(barcode)
        with db() as c:
            r = c.execute("SELECT * FROM products WHERE barcode=?", (resolve_barcode(c, barcode),)).fetchone()
        if r is None:
            raise HTTPException(404, "product not found")
        return product_dict(r)

    @router.get("/{barcode}/photo/{role}")
    def get_photo(barcode: str, role: str, user: dict = Depends(user_dep)):
        _bc(barcode)
        _role(role)
        p = photo_file(barcode, role)
        if p is None and LP.gs1_equivalent(barcode):
            p = photo_file(LP.gs1_equivalent(barcode), role)
        if p is None:
            raise HTTPException(404, "photo not found")
        return _photo_response(p)

    @router.put("/{barcode}/photo/{role}")
    async def put_photo(barcode: str, role: str, request: Request, user: dict = Depends(user_dep)):
        _bc(barcode)
        _role(role)
        rate_check(user["id"])
        data, err = await read_body(request)
        if err:
            return err
        mime = sniff_image(data)
        if mime is None:
            return _bad_image()
        with lock, db() as c:
            barcode = resolve_barcode(c, barcode)
            cur = c.execute("SELECT analysis_state FROM products WHERE barcode=?", (barcode,)).fetchone()
            if cur is None:
                return JSONResponse({"accepted": False, "reason": "no_product"}, status_code=404)
            if cur["analysis_state"] == "needs_photo" and photo_file(barcode, role):
                # the server asked for a better photo: ONE replacement is accepted, then the product goes back
                # to 'processing' (so a filled slot is protected again). Not counted as a new contribution.
                store_photo(barcode, role, data, mime, replace=True)
                c.execute("UPDATE products SET analysis_state='processing', analysis_note=NULL, updated_at=? "
                          "WHERE barcode=?", (now_iso(), barcode))
            else:
                if not store_photo(barcode, role, data, mime, replace=False):
                    return {"accepted": False, "reason": "slot_filled"}
                if cur["analysis_state"] == "needs_photo":  # a missing photo was supplied: back to the queue
                    c.execute("UPDATE products SET analysis_state='processing', analysis_note=NULL, updated_at=? "
                              "WHERE barcode=?", (now_iso(), barcode))
                else:
                    PR.auto_state(c, barcode, True)
                _bump(c, user["id"], now_iso(), photos=1)
        _labels_hook(barcode, role)
        return {"accepted": True, "reason": None}

    return router


# ------------------------------------------------------------- admin router
def make_admin_router(guard: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter(prefix="/admin/products", dependencies=[Depends(guard)])

    def _bc(barcode: str):
        if not valid_barcode(barcode):
            raise HTTPException(400, "barcode must be 8-14 digits")

    def _role(role: str):
        if role not in ROLES:
            raise HTTPException(400, "role must be nutrition, ingredients or product")

    def _awaiting(r) -> bool:
        return _is_nutrition_empty(r) and any(photo_file(r["barcode"], x) for x in ROLES)

    @router.get("")
    def search(query: str = "", limit: int = 50, offset: int = 0, state: str = ""):
        """state= none|processing|needs_photo|ready (stored state) or awaiting (has photos, no nutrition)."""
        limit, offset = max(1, min(limit, 200)), max(0, offset)
        state = state.strip()
        if state and state != "awaiting" and state not in STATES:
            raise HTTPException(400, "state must be one of: " + ", ".join(STATES) + ", awaiting")
        where, a = [], []
        s = query.strip()
        if s:
            like = "%" + s.replace("!", "!!").replace("%", "!%").replace("_", "!_") + "%"
            where.append("(barcode LIKE ? ESCAPE '!' OR name LIKE ? ESCAPE '!' OR brand LIKE ? ESCAPE '!' "
                         "OR name_te LIKE ? ESCAPE '!')")
            a += [like] * 4
        if state in STATES:
            where.append("analysis_state=?")
            a.append(state)
        elif state == "awaiting":
            where.append(" AND ".join(f"{c} IS NULL" for c in NUTRIENT_COL.values()))
        q = "FROM products" + (" WHERE " + " AND ".join(where) if where else "")
        order = " ORDER BY updated_at DESC, barcode"
        with db() as c:
            if state == "awaiting":  # photo files live on disk: filter in Python
                rows = [r for r in c.execute(f"SELECT * {q}{order}", a).fetchall() if _awaiting(r)]
                total, rows = len(rows), rows[offset:offset + limit]
            else:
                total = c.execute(f"SELECT COUNT(*) {q}", a).fetchone()[0]
                rows = c.execute(f"SELECT * {q}{order} LIMIT ? OFFSET ?", a + [limit, offset]).fetchall()
        return JSONResponse([product_dict(r, admin=True) for r in rows], headers={"X-Total-Count": str(total)})

    @router.get("/stats")
    def stats():
        """Totals only. states = stored analysis_state counts; awaiting_analysis = has photos, no nutrition."""
        nut = " AND ".join(f"{c} IS NULL" for c in NUTRIENT_COL.values())
        with db() as c:
            n = c.execute("SELECT COUNT(*) FROM products").fetchone()[0]
            wn = c.execute(f"SELECT COUNT(*) FROM products WHERE NOT ({nut})").fetchone()[0]
            wi = c.execute("SELECT COUNT(*) FROM products WHERE ingredients_text IS NOT NULL "
                           "AND ingredients_text != ''").fetchone()[0]
            states = {st: 0 for st in STATES}
            for st, k in c.execute("SELECT analysis_state, COUNT(*) FROM products GROUP BY analysis_state"):
                if st in states:
                    states[st] = k
            aw = sum(1 for r in c.execute(f"SELECT barcode FROM products WHERE {nut}").fetchall()
                     if any(photo_file(r["barcode"], x) for x in ROLES))
        return {"products": n, "with_nutrition": wn, "with_ingredients": wi, "photos": count_photos(),
                "states": states, "awaiting_analysis": aw}

    @router.get("/{barcode}")
    def get_one(barcode: str):
        _bc(barcode)
        with db() as c:
            r = c.execute("SELECT * FROM products WHERE barcode=?", (barcode,)).fetchone()
        if r is None:
            raise HTTPException(404, "product not found")
        return product_dict(r, admin=True)

    @router.put("/{barcode}")
    async def edit(barcode: str, request: Request):
        _bc(barcode)
        try:
            body = await request.json()
            upd = clean_product(body, partial=True, admin=True)
            if "name" in upd and not upd["name"]:
                raise BadInput("name cannot be empty")
        except ValueError:
            raise HTTPException(400, "body must be JSON")
        except BadInput as e:
            raise HTTPException(400, str(e))
        with lock, db() as c:
            try:
                r = PR.admin_update(c, barcode, upd, now_iso(), any(photo_file(barcode, x) for x in ROLES))
            except BadInput as e:
                raise HTTPException(400, str(e))
            if r is None:
                raise HTTPException(404, "product not found")
        return product_dict(r, admin=True)

    @router.delete("/{barcode}")
    def delete(barcode: str):
        _bc(barcode)
        with lock, db() as c:
            n = c.execute("DELETE FROM products WHERE barcode=?", (barcode,)).rowcount
            for role in ROLES:
                _remove_photo(barcode, role)
            for name in ("label.json", "cutout.webp", "clean.webp"):  # F1.2 outputs, so the folder can go too
                try:
                    (PRODUCTS_DIR / barcode / name).unlink()
                except OSError:
                    pass
            try:
                (PRODUCTS_DIR / barcode).rmdir()
            except OSError:
                pass
        if not n:
            raise HTTPException(404, "product not found")
        return {"ok": True}

    @router.get("/{barcode}/photo/{role}")
    def get_photo(barcode: str, role: str):
        _bc(barcode)
        _role(role)
        p = photo_file(barcode, role)
        if p is None:
            raise HTTPException(404, "photo not found")
        return _photo_response(p)

    @router.put("/{barcode}/photo/{role}")
    async def put_photo(barcode: str, role: str, request: Request):
        _bc(barcode)
        _role(role)
        data, err = await read_body(request)
        if err:
            return err
        mime = sniff_image(data)
        if mime is None:
            return _bad_image()
        with lock, db() as c:
            if c.execute("SELECT 1 FROM products WHERE barcode=?", (barcode,)).fetchone() is None:
                return JSONResponse({"accepted": False, "reason": "no_product"}, status_code=404)
            store_photo(barcode, role, data, mime, replace=True)
            c.execute("UPDATE products SET updated_at=? WHERE barcode=?", (now_iso(), barcode))
            PR.auto_state(c, barcode, True)
        _labels_hook(barcode, role)
        return {"accepted": True, "reason": None}

    @router.delete("/{barcode}/photo/{role}")
    def delete_photo(barcode: str, role: str):
        _bc(barcode)
        _role(role)
        with lock:
            n = _remove_photo(barcode, role)
        if not n:
            raise HTTPException(404, "photo not found")
        return {"ok": True}

    return router
