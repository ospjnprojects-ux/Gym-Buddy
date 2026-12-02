"""Name-check answers from the phone's Food > Quiz & Knowledge (ADDENDUM Q1).

Phone (Bearer, same gate as the other data endpoints):
  POST /api/food/review   {answers:[{client_id,item_id,field,verdict,suggestion?,note?,at}]}
                          -> {ok, stored, duplicates}   idempotent on (user, client_id)
Admin (loopback + token): GET /admin/food/review[?item_id=&field=] -> per item/field counts, suggestions, latest.
The text is readable by the server on purpose (like feedback). Nothing else leaves the phone with it, and no
user id or token is ever put into the logbook (events carry the route template only)."""
import re
from typing import Callable, List, Optional

from fastapi import APIRouter, Depends, Query
from fastapi.responses import JSONResponse
from pydantic import BaseModel

DDL = ["""CREATE TABLE IF NOT EXISTS food_review (
    user_id TEXT NOT NULL, client_id TEXT NOT NULL, item_id TEXT NOT NULL, field TEXT NOT NULL,
    verdict TEXT NOT NULL, suggestion TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
    at TEXT NOT NULL DEFAULT '', received_at TEXT NOT NULL,
    PRIMARY KEY(user_id, client_id))""",
       "CREATE INDEX IF NOT EXISTS idx_food_review_item ON food_review(item_id, field)"]

MAX_ANSWERS = 200           # per request
MAX_TOTAL_PER_USER = 20000  # stored rows per user (a runaway client cannot fill the disk)
MAX_SUGGESTION = 120
MAX_NOTE = 300
FIELDS = ("name_te", "fact")
VERDICTS = ("correct", "wrong", "unsure")
ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,128}$")
ITEM_RE = re.compile(r"^[a-z0-9_]{1,64}$")
_CTRL = re.compile("[\x00-\x1f\x7f‎‏‪-‮]")  # control + bidi override characters


def ensure_tables(c) -> None:
    for s in DDL:
        c.execute(s)


def clean_text(x, limit: int) -> Optional[str]:
    """Plain text only: Telugu and any letters allowed, control characters dropped, angle brackets refused.
    None means rejected."""
    if x is None:
        return ""
    if not isinstance(x, str):
        return None
    s = _CTRL.sub("", x).strip()
    if "<" in s or ">" in s:
        return None
    return s[:limit]


class Answer(BaseModel):
    client_id: str
    item_id: str
    field: str
    verdict: str
    suggestion: Optional[str] = None
    note: Optional[str] = None
    at: Optional[str] = None


class ReviewBody(BaseModel):
    answers: List[Answer]


def _err(status, code, msg, **extra):
    return JSONResponse({"error": code, "message": msg, "detail": msg, **extra}, status_code=status)


def validate(a: Answer):
    """-> row dict, or an error string."""
    if not ID_RE.match(a.client_id):
        return "client_id must be 8-128 characters of A-Z a-z 0-9 _ -"
    if not ITEM_RE.match(a.item_id):
        return "item_id must be 1-64 characters of a-z 0-9 _"
    if a.field not in FIELDS:
        return "field must be one of: " + ", ".join(FIELDS)
    if a.verdict not in VERDICTS:
        return "verdict must be one of: " + ", ".join(VERDICTS)
    sug = clean_text(a.suggestion, MAX_SUGGESTION)
    note = clean_text(a.note, MAX_NOTE)
    if sug is None or note is None:
        return "suggestion and note must be plain text (no HTML)"
    at = clean_text(a.at, 40)
    if at is None:
        return "at must be a timestamp"
    if a.verdict != "wrong":
        sug = ""  # only a 'wrong' answer carries a replacement
    return {"client_id": a.client_id, "item_id": a.item_id, "field": a.field, "verdict": a.verdict,
            "suggestion": sug, "note": note, "at": at}


def make_router(user_dep: Callable, db: Callable, lock, now_iso: Callable) -> APIRouter:
    router = APIRouter()

    @router.post("/api/food/review")
    def post_review(body: ReviewBody, user: dict = Depends(user_dep)):
        if len(body.answers) > MAX_ANSWERS:
            return _err(413, "too_many_answers", f"at most {MAX_ANSWERS} answers per request", limit=MAX_ANSWERS)
        rows = []
        for i, a in enumerate(body.answers):
            r = validate(a)
            if isinstance(r, str):
                return _err(400, "bad_request", f"answer {i}: {r}", index=i)
            rows.append(r)
        uid = user["id"]
        stored = dup = 0
        ts = now_iso()
        with lock, db() as c:
            have = c.execute("SELECT COUNT(*) FROM food_review WHERE user_id=?", (uid,)).fetchone()[0]
            for r in rows:
                cur = c.execute(
                    "INSERT OR IGNORE INTO food_review(user_id,client_id,item_id,field,verdict,suggestion,note,at,"
                    "received_at) SELECT ?,?,?,?,?,?,?,?,? WHERE ? < ?",
                    (uid, r["client_id"], r["item_id"], r["field"], r["verdict"], r["suggestion"], r["note"],
                     r["at"], ts, have + stored, MAX_TOTAL_PER_USER))
                if cur.rowcount:
                    stored += 1
                else:
                    dup += 1
        return {"ok": True, "stored": stored, "duplicates": dup}

    return router


def aggregate(c, item_id: str = "", field: str = "") -> dict:
    """Each user's LATEST answer per (item, field) counts once; suggestions are those latest 'wrong' answers."""
    q = "SELECT * FROM food_review"
    cond, args = [], []
    if item_id:
        cond.append("item_id=?")
        args.append(item_id)
    if field:
        cond.append("field=?")
        args.append(field)
    if cond:
        q += " WHERE " + " AND ".join(cond)
    q += " ORDER BY at, received_at, rowid"
    latest: dict = {}
    total = 0
    for r in c.execute(q, args):
        total += 1
        latest[(r["item_id"], r["field"], r["user_id"])] = r  # later rows overwrite earlier ones
    items: dict = {}
    users = set()
    for (iid, fld, uid), r in latest.items():
        users.add(uid)
        it = items.setdefault((iid, fld), {"item_id": iid, "field": fld,
                                           "counts": {"correct": 0, "wrong": 0, "unsure": 0},
                                           "_sug": {}, "_notes": {}, "latest": None})
        it["counts"][r["verdict"]] += 1
        if r["suggestion"]:
            it["_sug"].setdefault(r["suggestion"], set()).add(uid)
        if r["note"]:
            it["_notes"].setdefault(r["note"], set()).add(uid)
        cur = (r["at"], r["received_at"])
        if it["latest"] is None or cur >= it["latest"]["_k"]:
            it["latest"] = {"_k": cur, "verdict": r["verdict"], "suggestion": r["suggestion"], "note": r["note"],
                            "at": r["at"]}
    out = []
    for key in sorted(items):
        it = items[key]
        sug = sorted(it.pop("_sug").items(), key=lambda kv: (-len(kv[1]), kv[0]))
        notes = sorted(it.pop("_notes").items(), key=lambda kv: (-len(kv[1]), kv[0]))
        it["suggestions"] = [{"text": t, "count": len(u), "users": len(u)} for t, u in sug]
        it["notes"] = [{"text": t, "count": len(u)} for t, u in notes]
        it["latest"].pop("_k")
        out.append(it)
    return {"answers": total, "users": len(users), "items": out}


def make_admin_router(guard: Callable, db: Callable) -> APIRouter:
    router = APIRouter(prefix="/admin", dependencies=[Depends(guard)])

    @router.get("/food/review")
    def admin_review(item_id: str = Query("", max_length=64), field: str = Query("", max_length=16)):
        if field and field not in FIELDS:
            return _err(400, "bad_request", "field must be one of: " + ", ".join(FIELDS))
        with db() as c:
            return aggregate(c, item_id, field)

    return router
