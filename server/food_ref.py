"""HTTP side of the food reference data (0.14.0): ingredient database + shipped/typical dishes.

Phone (Bearer, same gate as the other data endpoints):
  GET /api/nutrients                      the fixed nutrient list (same file the phone ships)
  GET /api/ingredients?since=<v>&limit=   paged delta, tombstones included
  GET /api/dishes_ref?since=<v>&limit=    same for dishes
Admin (loopback + token): /admin/ingredients, /admin/dishes_ref (list, get, edit, delete, import, stats).
Public reference data only: no user id, diary, weights or meals appear anywhere in these tables."""
import json
from typing import Callable

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import JSONResponse

import food_rules as FR
from food_rules import BadInput

DELTA_DEFAULT = 200
DELTA_MAX = 500


def _json_error(msg, status=400):
    return JSONResponse({"error": "bad_request", "message": msg}, status_code=status)


def make_router(user_dep: Callable, db: Callable) -> APIRouter:
    router = APIRouter()

    def _paging(since: int, limit: int):
        if since < 0:
            raise HTTPException(400, "since must be 0 or more")
        return since, max(1, min(limit, DELTA_MAX))

    @router.get("/api/nutrients")
    def nutrients(user: dict = Depends(user_dep)):
        return FR.NUTRIENT_DOC

    @router.get("/api/ingredients")
    def ingredients(since: int = 0, limit: int = DELTA_DEFAULT, user: dict = Depends(user_dep)):
        since, limit = _paging(since, limit)
        with db() as c:
            return FR.delta(c, "ingredients", since, limit, FR.ingredient_public)

    @router.get("/api/dishes_ref")
    def dishes(since: int = 0, limit: int = DELTA_DEFAULT, user: dict = Depends(user_dep)):
        since, limit = _paging(since, limit)
        with db() as c:
            return FR.delta(c, "dishes_ref", since, limit, FR.dish_public)

    return router


def make_admin_router(guard: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter(prefix="/admin", dependencies=[Depends(guard)])

    async def _body(request: Request):
        try:
            return await request.json()
        except ValueError:
            raise HTTPException(400, "body must be JSON")

    def _importable(body):
        items = body.get("items") if isinstance(body, dict) else body
        if not isinstance(items, list):
            raise HTTPException(400, "body must be a JSON array (or {\"items\": [...]})")
        if len(items) > FR.IMPORT_MAX:
            raise HTTPException(400, f"at most {FR.IMPORT_MAX} rows per import")
        return items

    def _run_import(items, cleaner, upserter, table, dry_run):
        report = {"created": 0, "updated": 0, "unchanged": 0, "rejected": [], "dry_run": dry_run}
        ts = now_iso()
        seen: set = set()
        with lock, db() as c:
            for i, raw in enumerate(items):
                rid = raw.get("id") if isinstance(raw, dict) and isinstance(raw.get("id"), str) else None
                try:
                    item = cleaner(raw, c)
                    if item["id"] in seen:
                        raise BadInput("duplicate id in this import")
                    seen.add(item["id"])
                except BadInput as e:
                    report["rejected"].append({"index": i, "id": rid, "reasons": e.reasons})
                    continue
                if dry_run:
                    prev = c.execute(f"SELECT deleted FROM {table} WHERE id=?", (item["id"],)).fetchone()
                    report["updated" if prev is not None and not prev["deleted"] else "created"] += 1
                    continue
                report[upserter(c, item, ts)] += 1
            report["version"] = FR.current_version(c, "ingredients" if table == "ingredients" else "dishes")
        return report

    # ------------------------------------------------------- ingredients
    @router.post("/ingredients/import")
    async def import_ingredients(request: Request, dry_run: bool = False):
        items = _importable(await _body(request))
        return _run_import(items, lambda raw, c: FR.clean_ingredient(raw), FR.upsert_ingredient, "ingredients",
                           dry_run)

    @router.get("/ingredients/stats")
    def ingredient_stats():
        with db() as c:
            return FR.stats(c)

    @router.get("/ingredients")
    def list_ingredients(query: str = "", group: str = "", confidence: str = "", limit: int = 50,
                         offset: int = 0):
        if group and group not in FR.GROUPS:
            raise HTTPException(400, "group must be one of: " + ", ".join(FR.GROUPS))
        if confidence and confidence not in FR.CONFIDENCE:
            raise HTTPException(400, "confidence must be one of: " + ", ".join(FR.CONFIDENCE))
        with db() as c:
            rows, total = FR.search_ingredients(c, query, group, confidence, limit, offset)
        return JSONResponse(rows, headers={"X-Total-Count": str(total)})

    @router.get("/ingredients/{rid}")
    def get_ingredient(rid: str):
        with db() as c:
            r = c.execute("SELECT * FROM ingredients WHERE id=? AND deleted=0", (rid,)).fetchone()
        if r is None:
            raise HTTPException(404, "ingredient not found")
        return FR.ingredient_public(r)

    @router.put("/ingredients/{rid}")
    async def edit_ingredient(rid: str, request: Request):
        patch = await _body(request)
        if not isinstance(patch, dict):
            raise HTTPException(400, "body must be a JSON object")
        with lock, db() as c:
            r = c.execute("SELECT * FROM ingredients WHERE id=? AND deleted=0", (rid,)).fetchone()
            if r is None:
                raise HTTPException(404, "ingredient not found")
            try:
                item = FR.clean_ingredient(FR.merge_ingredient(FR.ingredient_public(r), {**patch, "id": rid}) | {"id": rid})
            except BadInput as e:
                return JSONResponse({"error": "bad_request", "message": str(e), "reasons": e.reasons}, status_code=400)
            FR.upsert_ingredient(c, item, now_iso())
            return FR.ingredient_public(c.execute("SELECT * FROM ingredients WHERE id=?", (rid,)).fetchone())

    @router.delete("/ingredients/{rid}")
    def delete_ingredient(rid: str, force: bool = False):
        with lock, db() as c:
            used = FR.dishes_using(c, rid)
            if used and not force:
                return JSONResponse({"error": "in_use", "message": "dishes use this ingredient; pass force=true",
                                     "dishes": used[:20]}, status_code=409)
            if not FR.tombstone(c, "ingredients", rid, now_iso()):
                raise HTTPException(404, "ingredient not found")
        return {"ok": True}

    # ------------------------------------------------------------ dishes
    @router.post("/dishes_ref/import")
    async def import_dishes(request: Request, dry_run: bool = False):
        items = _importable(await _body(request))
        return _run_import(items, lambda raw, c: FR.clean_dish(raw, lambda i: FR.ingredient_exists(c, i)),
                           FR.upsert_dish, "dishes_ref", dry_run)

    @router.get("/dishes_ref")
    def list_dishes(query: str = "", category: str = "", limit: int = 50, offset: int = 0):
        if category and category not in FR.DISH_CATEGORIES:
            raise HTTPException(400, "category must be one of: " + ", ".join(FR.DISH_CATEGORIES))
        with db() as c:
            rows, total = FR.search_dishes(c, query, category, limit, offset)
        return JSONResponse(rows, headers={"X-Total-Count": str(total)})

    @router.get("/dishes_ref/{rid}")
    def get_dish(rid: str):
        with db() as c:
            r = c.execute("SELECT * FROM dishes_ref WHERE id=? AND deleted=0", (rid,)).fetchone()
        if r is None:
            raise HTTPException(404, "dish not found")
        return FR.dish_public(r)

    @router.put("/dishes_ref/{rid}")
    async def edit_dish(rid: str, request: Request):
        patch = await _body(request)
        if not isinstance(patch, dict):
            raise HTTPException(400, "body must be a JSON object")
        with lock, db() as c:
            r = c.execute("SELECT * FROM dishes_ref WHERE id=? AND deleted=0", (rid,)).fetchone()
            if r is None:
                raise HTTPException(404, "dish not found")
            try:
                item = FR.clean_dish(FR.merge_dish(FR.dish_public(r), patch) | {"id": rid},
                                     lambda i: FR.ingredient_exists(c, i))
            except BadInput as e:
                return JSONResponse({"error": "bad_request", "message": str(e), "reasons": e.reasons}, status_code=400)
            FR.upsert_dish(c, item, now_iso())
            return FR.dish_public(c.execute("SELECT * FROM dishes_ref WHERE id=?", (rid,)).fetchone())

    @router.delete("/dishes_ref/{rid}")
    def delete_dish(rid: str):
        with lock, db() as c:
            if not FR.tombstone(c, "dishes_ref", rid, now_iso()):
                raise HTTPException(404, "dish not found")
        return {"ok": True}

    return router
