"""Food reference data rules (0.14.0): the INGREDIENT database and the shipped/typical DISH list.

Shared by the HTTP server (food_ref.py) and the MCP process (mcp_tools.py), so standard library only.
This is PUBLIC REFERENCE data: nothing here knows about users, diaries, weights or meals.

Nutrient list: data_assets/nutrients.json (single source of truth, shared with the phone, see its "format"
description in docs/CONTRACT.md ADDENDUM X4). All nutrient values are per 100 g of the edible portion;
null = UNKNOWN (never 0).

Versioning: every row carries a `version` taken from a per-kind counter (one counter step per written
row, so versions are unique and paging by `version > since` is exact). Deletes are tombstones (deleted=1,
new version) so phones can drop rows in a delta."""
import json
import re
from pathlib import Path
from typing import Callable, Optional

ASSET_DIR = Path(__file__).resolve().parent / "data_assets"
NUTRIENTS_PATH = ASSET_DIR / "nutrients.json"


def load_nutrients() -> dict:
    return json.loads(NUTRIENTS_PATH.read_text(encoding="utf-8"))


NUTRIENT_DOC = load_nutrients()
NUTRIENT_LIST_VERSION = NUTRIENT_DOC["version"]
NUTRIENT_KEYS = tuple(n["key"] for n in NUTRIENT_DOC["nutrients"])
NUTRIENT_MAX = {n["key"]: float(n["max"]) for n in NUTRIENT_DOC["nutrients"]}

GROUPS = ("cereal", "millet", "pulse", "vegetable", "leafy_vegetable", "root_tuber", "fruit", "nut_seed", "spice",
          "oil_fat", "dairy", "egg", "meat", "fish", "sugar", "beverage", "condiment", "prepared", "other")
ING_STATES = ("raw", "cooked", "prepared")
CONFIDENCE = ("draft", "verified", "estimated")
METHODS = ("raw", "boiled", "steamed", "pressure_cooked", "deep_fried", "shallow_fried", "roasted", "baked",
           "grilled", "sauteed", "just_heated", "fermented")
DISH_METHODS = METHODS + ("mixed",)
DISH_CATEGORIES = ("breakfast", "rice_staples", "pappu_dal", "kura_curry", "pachadi_chutney", "snack", "sweet",
                   "drink", "other")

ID_RE = re.compile(r"[a-z0-9][a-z0-9_]{1,63}")
UNIT_RE = re.compile(r"[a-z][a-z0-9 _-]{0,29}")
NAME_MAX = 120
ALIAS_MAX = 60
ALIASES_MAX = 30
SOURCE_MAX = 100
SOURCE_REF_MAX = 500
NOTES_MAX = 500
UNIT_WEIGHTS_MAX = 20
DISH_INGREDIENTS_MAX = 40
IMPORT_MAX = 2000

DDL = (
    """CREATE TABLE IF NOT EXISTS food_ref_meta (k TEXT PRIMARY KEY, v INTEGER NOT NULL)""",
    """CREATE TABLE IF NOT EXISTS ingredients (
        id TEXT PRIMARY KEY, name_en TEXT NOT NULL, name_te TEXT, aliases TEXT NOT NULL DEFAULT '[]',
        grp TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'raw', nutrients TEXT NOT NULL DEFAULT '{}',
        edible_pct REAL, factors TEXT NOT NULL DEFAULT '{}', unit_weights TEXT NOT NULL DEFAULT '{}',
        source TEXT NOT NULL, source_ref TEXT, confidence TEXT NOT NULL DEFAULT 'draft',
        version INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0)""",
    "CREATE INDEX IF NOT EXISTS idx_ingredients_ver ON ingredients(version)",
    """CREATE TABLE IF NOT EXISTS dishes_ref (
        id TEXT PRIMARY KEY, name_en TEXT NOT NULL, name_te TEXT, aliases TEXT NOT NULL DEFAULT '[]',
        category TEXT NOT NULL, ingredients TEXT NOT NULL DEFAULT '[]', method TEXT NOT NULL DEFAULT 'mixed',
        portion TEXT, cooked_weight_g REAL, source TEXT NOT NULL, notes TEXT,
        version INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0)""",
    "CREATE INDEX IF NOT EXISTS idx_dishes_ref_ver ON dishes_ref(version)",
)


def ensure_tables(c) -> None:
    for stmt in DDL:
        c.execute(stmt)


class BadInput(Exception):
    """`reasons` is the list of every problem found (an import reports them all)."""

    def __init__(self, reasons):
        self.reasons = [reasons] if isinstance(reasons, str) else list(reasons)
        super().__init__("; ".join(self.reasons))


# ------------------------------------------------------------------ cleaning
def _text(x, field: str, limit: int, errs: list, required: bool = False) -> Optional[str]:
    if x is None:
        if required:
            errs.append(f"{field} is required")
        return None
    if not isinstance(x, str):
        errs.append(f"{field} must be text")
        return None
    s = "".join(ch for ch in x if ch >= " " and ch != "\x7f").strip()
    if len(s) > limit:
        errs.append(f"{field} is longer than {limit} characters")
        return None
    if not s:
        if required:
            errs.append(f"{field} is required")
        return None
    return s


def _num(x, field: str, lo: float, hi: float, errs: list, lo_open: bool = False) -> Optional[float]:
    if isinstance(x, bool) or not isinstance(x, (int, float)):
        errs.append(f"{field} must be a number")
        return None
    v = float(x)
    if v != v or v in (float("inf"), float("-inf")) or v > hi or v < lo or (lo_open and v <= lo):
        errs.append(f"{field} must be {'above' if lo_open else 'between'} {lo:g}"
                    f"{'' if lo_open else ' and ' + format(hi, 'g')}" + (f" (max {hi:g})" if lo_open else ""))
        return None
    return v


def _id(x, errs: list, field: str = "id") -> Optional[str]:
    if not isinstance(x, str) or not ID_RE.fullmatch(x):
        errs.append(f"{field} must be 2-64 characters of a-z, 0-9 and _ (starting with a letter or digit)")
        return None
    return x


def _names(body: dict, errs: list) -> tuple:
    names = body.get("names")
    if not isinstance(names, dict):
        errs.append("names must be an object {en, te, aliases}")
        return None, None, []
    extra = set(names) - {"en", "te", "aliases"}
    if extra:
        errs.append("unknown names key: " + ", ".join(sorted(extra)))
    en = _text(names.get("en"), "names.en", NAME_MAX, errs, required=True)
    te = _text(names.get("te"), "names.te", NAME_MAX, errs)
    al = names.get("aliases", [])
    out: list = []
    if al is None:
        al = []
    if not isinstance(al, list):
        errs.append("names.aliases must be a list")
    else:
        if len(al) > ALIASES_MAX:
            errs.append(f"at most {ALIASES_MAX} aliases")
        seen = {(en or "").lower(), (te or "").lower()}
        for a in al[:ALIASES_MAX]:
            s = _text(a, "alias", ALIAS_MAX, errs)
            if s and s.lower() not in seen:
                seen.add(s.lower())
                out.append(s)
    return en, te, out


def _cross_check(n: dict, errs: list) -> None:
    def g(k):
        return n.get(k)
    parts = [g(k) for k in ("protein_g", "carbs_g", "fat_g", "water_g")]
    if all(p is not None for p in parts) and sum(parts) > 105:
        errs.append("protein + carbs + fat + water exceeds 105 g per 100 g")
    if g("sugars_g") is not None and g("carbs_g") is not None and g("sugars_g") > g("carbs_g") + 0.5:
        errs.append("sugars_g is more than carbs_g")
    if g("fibre_g") is not None and g("carbs_g") is not None and g("fibre_g") > g("carbs_g") + 0.5:
        errs.append("fibre_g is more than carbs_g (carbs include fibre)")
    fats = [g(k) for k in ("sat_fat_g", "mono_fat_g", "poly_fat_g", "trans_fat_g")]
    if g("fat_g") is not None and all(f is not None for f in fats[:3]) and sum(f for f in fats if f) > g("fat_g") * 1.1 + 0.5:
        errs.append("saturated + mono + poly + trans fat is more than fat_g")


def clean_nutrients(raw, errs: list) -> dict:
    """-> full dict over the fixed list, null = unknown. Unknown keys and out-of-range values are errors."""
    if raw is None:
        raw = {}
    if not isinstance(raw, dict):
        errs.append("nutrients must be an object")
        return {k: None for k in NUTRIENT_KEYS}
    bad = [k for k in raw if k not in NUTRIENT_MAX]
    if bad:
        errs.append("unknown nutrient key: " + ", ".join(sorted(map(str, bad))[:5]))
    out = {}
    for k in NUTRIENT_KEYS:
        v = raw.get(k)
        if v is None:
            out[k] = None
            continue
        if isinstance(v, bool) or not isinstance(v, (int, float)):
            errs.append(f"nutrient {k} must be a number or null")
            out[k] = None
            continue
        v = float(v)
        if v != v or not 0 <= v <= NUTRIENT_MAX[k]:
            errs.append(f"nutrient {k} must be between 0 and {NUTRIENT_MAX[k]:g}")
            out[k] = None
            continue
        out[k] = v
    _cross_check(out, errs)
    return out


def clean_factors(raw, errs: list) -> dict:
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        errs.append("factors must be an object")
        return {}
    out: dict = {}
    for k in raw:
        if k not in ("yield", "cooked_of", "oil_absorption"):
            errs.append(f"unknown factors key: {k}")
    if raw.get("yield") is not None:
        v = _num(raw["yield"], "factors.yield", 0.1, 10, errs)
        if v is not None:
            out["yield"] = v
    if raw.get("cooked_of") is not None:
        v = _id(raw["cooked_of"], errs, "factors.cooked_of")
        if v:
            out["cooked_of"] = v
    oa = raw.get("oil_absorption")
    if oa is not None:
        if not isinstance(oa, dict):
            errs.append("factors.oil_absorption must be an object {method: grams of oil per 100 g raw}")
        else:
            d = {}
            for m, v in oa.items():
                if m not in METHODS or m == "raw":
                    errs.append(f"factors.oil_absorption: unknown method {m}")
                    continue
                x = _num(v, f"factors.oil_absorption.{m}", 0, 60, errs)
                if x is not None:
                    d[m] = x
            if d:
                out["oil_absorption"] = d
    return out


def clean_unit_weights(raw, errs: list, field: str = "unit_weights") -> dict:
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        errs.append(f"{field} must be an object {{unit: grams}}")
        return {}
    if len(raw) > UNIT_WEIGHTS_MAX:
        errs.append(f"at most {UNIT_WEIGHTS_MAX} unit weights")
    out = {}
    for u, v in list(raw.items())[:UNIT_WEIGHTS_MAX]:
        if not isinstance(u, str) or not UNIT_RE.fullmatch(u):
            errs.append(f"{field}: bad unit name {str(u)[:30]!r} (lowercase letters, digits, space, - or _)")
            continue
        x = _num(v, f"{field}.{u}", 0.1, 5000, errs)
        if x is not None:
            out[u] = x
    return out


def clean_ingredient(body) -> dict:
    """Full validation of the public ingredient shape (no version/updated_at/deleted). Raises BadInput
    with EVERY problem. source and confidence are required."""
    if not isinstance(body, dict):
        raise BadInput("each ingredient must be an object")
    errs: list = []
    iid = _id(body.get("id"), errs)
    en, te, aliases = _names(body, errs)
    group = body.get("group")
    if group not in GROUPS:
        errs.append("group must be one of: " + ", ".join(GROUPS))
    state = body.get("state", "raw")
    if state not in ING_STATES:
        errs.append("state must be one of: " + ", ".join(ING_STATES))
    nutrients = clean_nutrients(body.get("nutrients"), errs)
    edible = None
    if body.get("edible_pct") is not None:
        edible = _num(body["edible_pct"], "edible_pct", 0, 100, errs, lo_open=True)
    factors = clean_factors(body.get("factors"), errs)
    if factors.get("cooked_of") == iid and iid:
        errs.append("factors.cooked_of cannot point to itself")
    units = clean_unit_weights(body.get("unit_weights"), errs)
    source = _text(body.get("source"), "source", SOURCE_MAX, errs, required=True)
    source_ref = _text(body.get("source_ref"), "source_ref", SOURCE_REF_MAX, errs)
    conf = body.get("confidence")
    if conf not in CONFIDENCE:
        errs.append("confidence is required: one of " + ", ".join(CONFIDENCE))
    known = {"id", "names", "group", "state", "nutrients", "edible_pct", "factors", "unit_weights", "source",
             "source_ref", "confidence", "version", "updated_at", "deleted"}
    extra = [k for k in body if k not in known]
    if extra:
        errs.append("unknown field: " + ", ".join(sorted(map(str, extra))[:5]))
    if errs:
        raise BadInput(errs)
    return {"id": iid, "names": {"en": en, "te": te, "aliases": aliases}, "group": group, "state": state,
            "nutrients": nutrients, "edible_pct": edible, "factors": factors, "unit_weights": units,
            "source": source, "source_ref": source_ref, "confidence": conf}


def clean_dish(body, known_ingredients: Optional[Callable[[str], bool]] = None) -> dict:
    if not isinstance(body, dict):
        raise BadInput("each dish must be an object")
    errs: list = []
    did = _id(body.get("id"), errs)
    en, te, aliases = _names(body, errs)
    cat = body.get("category")
    if cat not in DISH_CATEGORIES:
        errs.append("category must be one of: " + ", ".join(DISH_CATEGORIES))
    method = body.get("method", "mixed")
    if method not in DISH_METHODS:
        errs.append("method must be one of: " + ", ".join(DISH_METHODS))
    ings_in = body.get("ingredients")
    ings: list = []
    if not isinstance(ings_in, list) or not ings_in:
        errs.append("ingredients must be a non-empty list of {ingredientId, rawG}")
    else:
        if len(ings_in) > DISH_INGREDIENTS_MAX:
            errs.append(f"at most {DISH_INGREDIENTS_MAX} ingredients per dish")
        for i, it in enumerate(ings_in[:DISH_INGREDIENTS_MAX]):
            if not isinstance(it, dict):
                errs.append(f"ingredients[{i}] must be an object")
                continue
            sub: list = []
            iid = _id(it.get("ingredientId"), sub, f"ingredients[{i}].ingredientId")
            g = _num(it.get("rawG"), f"ingredients[{i}].rawG", 0, 20000, sub, lo_open=True)
            m = it.get("method")
            if m is not None and m not in METHODS:
                sub.append(f"ingredients[{i}].method must be one of: " + ", ".join(METHODS))
            if set(it) - {"ingredientId", "rawG", "method"}:
                sub.append(f"ingredients[{i}] has unknown keys")
            if iid and known_ingredients is not None and not known_ingredients(iid):
                sub.append(f"ingredients[{i}]: unknown ingredient {iid}")
            errs += sub
            if not sub:
                ings.append({"ingredientId": iid, "rawG": g, **({"method": m} if m else {})})
    portion = body.get("portion")
    if portion is not None:
        if not isinstance(portion, dict) or set(portion) - {"unit", "grams", "label_en", "label_te"}:
            errs.append("portion must be an object {unit, grams, label_en?, label_te?}")
            portion = None
        else:
            unit = portion.get("unit")
            if not isinstance(unit, str) or not UNIT_RE.fullmatch(unit):
                errs.append("portion.unit must be lowercase text such as piece, katori, plate")
            g = _num(portion.get("grams"), "portion.grams", 0.1, 5000, errs)
            le = _text(portion.get("label_en"), "portion.label_en", NAME_MAX, errs)
            lt = _text(portion.get("label_te"), "portion.label_te", NAME_MAX, errs)
            portion = {"unit": unit, "grams": g, **({"label_en": le} if le else {}), **({"label_te": lt} if lt else {})}
    cooked = None
    if body.get("cooked_weight_g") is not None:
        cooked = _num(body["cooked_weight_g"], "cooked_weight_g", 0, 50000, errs, lo_open=True)
    source = _text(body.get("source"), "source", SOURCE_MAX, errs, required=True)
    notes = _text(body.get("notes"), "notes", NOTES_MAX, errs)
    known = {"id", "names", "category", "ingredients", "method", "portion", "cooked_weight_g", "source", "notes",
             "version", "updated_at", "deleted"}
    extra = [k for k in body if k not in known]
    if extra:
        errs.append("unknown field: " + ", ".join(sorted(map(str, extra))[:5]))
    if errs:
        raise BadInput(errs)
    return {"id": did, "names": {"en": en, "te": te, "aliases": aliases}, "category": cat, "ingredients": ings,
            "method": method, "portion": portion, "cooked_weight_g": cooked, "source": source, "notes": notes}


# --------------------------------------------------------------- storage
def _j(x) -> str:
    return json.dumps(x, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def next_version(c, kind: str) -> int:
    c.execute("INSERT OR IGNORE INTO food_ref_meta(k, v) VALUES(?, 0)", (kind,))
    c.execute("UPDATE food_ref_meta SET v=v+1 WHERE k=?", (kind,))
    return c.execute("SELECT v FROM food_ref_meta WHERE k=?", (kind,)).fetchone()[0]


def current_version(c, kind: str) -> int:
    r = c.execute("SELECT v FROM food_ref_meta WHERE k=?", (kind,)).fetchone()
    return r[0] if r else 0


def ingredient_public(r, full: bool = True) -> dict:
    """Phone/MCP/admin shape. Tombstones come back as {id, version, deleted: true}."""
    if r["deleted"]:
        return {"id": r["id"], "version": r["version"], "deleted": True}
    n = json.loads(r["nutrients"])
    return {"id": r["id"], "version": r["version"], "deleted": False,
            "names": {"en": r["name_en"], "te": r["name_te"], "aliases": json.loads(r["aliases"])},
            "group": r["grp"], "state": r["state"], "nutrients": {k: n.get(k) for k in NUTRIENT_KEYS},
            "edible_pct": r["edible_pct"], "factors": json.loads(r["factors"]),
            "unit_weights": json.loads(r["unit_weights"]), "source": r["source"], "source_ref": r["source_ref"],
            "confidence": r["confidence"], "updated_at": r["updated_at"]}


def dish_public(r) -> dict:
    if r["deleted"]:
        return {"id": r["id"], "version": r["version"], "deleted": True}
    return {"id": r["id"], "version": r["version"], "deleted": False,
            "names": {"en": r["name_en"], "te": r["name_te"], "aliases": json.loads(r["aliases"])},
            "category": r["category"], "ingredients": json.loads(r["ingredients"]), "method": r["method"],
            "portion": json.loads(r["portion"]) if r["portion"] else None,
            "cooked_weight_g": r["cooked_weight_g"], "source": r["source"], "notes": r["notes"],
            "updated_at": r["updated_at"]}


def _content(pub: dict) -> dict:
    return {k: v for k, v in pub.items() if k not in ("version", "updated_at", "deleted")}


def upsert_ingredient(c, item: dict, ts: str) -> str:
    """item = clean_ingredient() output. -> 'created' | 'updated' | 'unchanged'. Caller holds the write lock."""
    r = c.execute("SELECT * FROM ingredients WHERE id=?", (item["id"],)).fetchone()
    if r is not None and not r["deleted"] and _j(_content(ingredient_public(r))) == _j(item):
        return "unchanged"
    v = next_version(c, "ingredients")
    vals = (item["names"]["en"], item["names"]["te"], _j(item["names"]["aliases"]), item["group"], item["state"],
            _j(item["nutrients"]), item["edible_pct"], _j(item["factors"]), _j(item["unit_weights"]),
            item["source"], item["source_ref"], item["confidence"], v, ts)
    if r is None:
        c.execute("INSERT INTO ingredients(name_en,name_te,aliases,grp,state,nutrients,edible_pct,factors,"
                  "unit_weights,source,source_ref,confidence,version,updated_at,deleted,id) "
                  "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,?)", vals + (item["id"],))
        return "created"
    c.execute("UPDATE ingredients SET name_en=?,name_te=?,aliases=?,grp=?,state=?,nutrients=?,edible_pct=?,"
              "factors=?,unit_weights=?,source=?,source_ref=?,confidence=?,version=?,updated_at=?,deleted=0 "
              "WHERE id=?", vals + (item["id"],))
    return "created" if r["deleted"] else "updated"


def upsert_dish(c, item: dict, ts: str) -> str:
    r = c.execute("SELECT * FROM dishes_ref WHERE id=?", (item["id"],)).fetchone()
    if r is not None and not r["deleted"] and _j(_content(dish_public(r))) == _j(item):
        return "unchanged"
    v = next_version(c, "dishes")
    vals = (item["names"]["en"], item["names"]["te"], _j(item["names"]["aliases"]), item["category"],
            _j(item["ingredients"]), item["method"], _j(item["portion"]) if item["portion"] else None,
            item["cooked_weight_g"], item["source"], item["notes"], v, ts)
    if r is None:
        c.execute("INSERT INTO dishes_ref(name_en,name_te,aliases,category,ingredients,method,portion,"
                  "cooked_weight_g,source,notes,version,updated_at,deleted,id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,0,?)",
                  vals + (item["id"],))
        return "created"
    c.execute("UPDATE dishes_ref SET name_en=?,name_te=?,aliases=?,category=?,ingredients=?,method=?,portion=?,"
              "cooked_weight_g=?,source=?,notes=?,version=?,updated_at=?,deleted=0 WHERE id=?",
              vals + (item["id"],))
    return "created" if r["deleted"] else "updated"


def tombstone(c, table: str, rid: str, ts: str) -> bool:
    kind = "ingredients" if table == "ingredients" else "dishes"
    r = c.execute(f"SELECT deleted FROM {table} WHERE id=?", (rid,)).fetchone()
    if r is None or r["deleted"]:
        return False
    c.execute(f"UPDATE {table} SET deleted=1, version=?, updated_at=? WHERE id=?", (next_version(c, kind), ts, rid))
    return True


def ingredient_exists(c, rid: str) -> bool:
    return c.execute("SELECT 1 FROM ingredients WHERE id=? AND deleted=0", (rid,)).fetchone() is not None


def dishes_using(c, ingredient_id: str) -> list:
    out = []
    for r in c.execute("SELECT id, ingredients FROM dishes_ref WHERE deleted=0"):
        if any(i.get("ingredientId") == ingredient_id for i in json.loads(r["ingredients"])):
            out.append(r["id"])
    return out


def merge_ingredient(existing_pub: dict, patch: dict) -> dict:
    """Partial edit: nutrients merge key by key (null clears one), names merge, other keys replace."""
    base = _content(existing_pub)
    for k, v in patch.items():
        if k == "nutrients" and isinstance(v, dict):
            base["nutrients"] = {**base["nutrients"], **v}
        elif k == "names" and isinstance(v, dict):
            base["names"] = {**base["names"], **v}
        elif k in ("id", "version", "updated_at", "deleted"):
            continue
        else:
            base[k] = v
    return base


def merge_dish(existing_pub: dict, patch: dict) -> dict:
    base = _content(existing_pub)
    for k, v in patch.items():
        if k == "names" and isinstance(v, dict):
            base["names"] = {**base["names"], **v}
        elif k in ("id", "version", "updated_at", "deleted"):
            continue
        else:
            base[k] = v
    return base


# ------------------------------------------------------------------ reading
def _like(q: str) -> str:
    return "%" + q.strip().replace("!", "!!").replace("%", "!%").replace("_", "!_") + "%"


def search_ingredients(c, query: str = "", group: str = "", confidence: str = "", limit: int = 50,
                       offset: int = 0) -> tuple:
    """-> (public dicts, total). Matches id, English, Telugu and aliases (substring, case-insensitive)."""
    where, a = ["deleted=0"], []
    if query.strip():
        like = _like(query)
        where.append("(id LIKE ? ESCAPE '!' OR name_en LIKE ? ESCAPE '!' OR name_te LIKE ? ESCAPE '!' "
                     "OR aliases LIKE ? ESCAPE '!')")
        a += [like] * 4
    if group:
        where.append("grp=?")
        a.append(group)
    if confidence:
        where.append("confidence=?")
        a.append(confidence)
    w = " WHERE " + " AND ".join(where)
    limit, offset = max(1, min(int(limit), 200)), max(0, int(offset))
    total = c.execute(f"SELECT COUNT(*) FROM ingredients{w}", a).fetchone()[0]
    rows = c.execute(f"SELECT * FROM ingredients{w} ORDER BY name_en COLLATE NOCASE, id LIMIT ? OFFSET ?",
                     a + [limit, offset]).fetchall()
    return [ingredient_public(r) for r in rows], total


def search_dishes(c, query: str = "", category: str = "", limit: int = 50, offset: int = 0) -> tuple:
    where, a = ["deleted=0"], []
    if query.strip():
        like = _like(query)
        where.append("(id LIKE ? ESCAPE '!' OR name_en LIKE ? ESCAPE '!' OR name_te LIKE ? ESCAPE '!' "
                     "OR aliases LIKE ? ESCAPE '!')")
        a += [like] * 4
    if category:
        where.append("category=?")
        a.append(category)
    w = " WHERE " + " AND ".join(where)
    limit, offset = max(1, min(int(limit), 200)), max(0, int(offset))
    total = c.execute(f"SELECT COUNT(*) FROM dishes_ref{w}", a).fetchone()[0]
    rows = c.execute(f"SELECT * FROM dishes_ref{w} ORDER BY name_en COLLATE NOCASE, id LIMIT ? OFFSET ?",
                     a + [limit, offset]).fetchall()
    return [dish_public(r) for r in rows], total


def delta(c, table: str, since: int, limit: int, public: Callable) -> dict:
    """Paged delta: rows with version > since (tombstones included), ascending. `more` = another page exists;
    the next call uses since=next_since. Unique per-row versions make the paging exact."""
    kind = "ingredients" if table == "ingredients" else "dishes"
    rows = c.execute(f"SELECT * FROM {table} WHERE version > ? ORDER BY version LIMIT ?", (since, limit + 1)).fetchall()
    more = len(rows) > limit
    rows = rows[:limit]
    items = [public(r) for r in rows]
    return {"items": items, "more": more, "next_since": rows[-1]["version"] if rows else since,
            "version": current_version(c, kind), "nutrient_list_version": NUTRIENT_LIST_VERSION}


def stats(c) -> dict:
    ing = {"total": 0, "by_confidence": {k: 0 for k in CONFIDENCE}, "by_group": {}, "by_state": {},
           "all_unknown": 0, "avg_known_nutrients": 0.0}
    known_sum = 0
    for r in c.execute("SELECT grp, state, confidence, nutrients FROM ingredients WHERE deleted=0"):
        ing["total"] += 1
        ing["by_confidence"][r["confidence"]] = ing["by_confidence"].get(r["confidence"], 0) + 1
        ing["by_group"][r["grp"]] = ing["by_group"].get(r["grp"], 0) + 1
        ing["by_state"][r["state"]] = ing["by_state"].get(r["state"], 0) + 1
        k = sum(1 for v in json.loads(r["nutrients"]).values() if v is not None)
        known_sum += k
        ing["all_unknown"] += k == 0
    if ing["total"]:
        ing["avg_known_nutrients"] = round(known_sum / ing["total"], 1)
    dishes = {"total": 0, "by_category": {}, "broken_references": 0}
    live = {r[0] for r in c.execute("SELECT id FROM ingredients WHERE deleted=0")}
    for r in c.execute("SELECT category, ingredients FROM dishes_ref WHERE deleted=0"):
        dishes["total"] += 1
        dishes["by_category"][r["category"]] = dishes["by_category"].get(r["category"], 0) + 1
        dishes["broken_references"] += any(i["ingredientId"] not in live for i in json.loads(r["ingredients"]))
    return {"ingredients": ing, "dishes": dishes, "nutrient_count": len(NUTRIENT_KEYS),
            "nutrient_list_version": NUTRIENT_LIST_VERSION,
            "versions": {"ingredients": current_version(c, "ingredients"), "dishes": current_version(c, "dishes")}}
