"""Product-database rules shared by the HTTP server (products.py) and the MCP process (mcp_tools.py).

Standard library only. Pure validation + the analysis-state rules (v0.13.0). Nothing here knows about users:
the products table never stores who contributed what."""
import re
from typing import Optional

NUTRIENT_KEYS = ("kcal", "protein", "carbs", "fat", "sugars", "fiber", "salt", "sat_fat")
NUTRIENT_COL = {k: k + "_100g" for k in NUTRIENT_KEYS}
NUTRIENT_MAX = {"kcal": 900.0, "protein": 100.0, "carbs": 100.0, "fat": 100.0, "sugars": 100.0,
                "fiber": 100.0, "salt": 100.0, "sat_fat": 100.0}
TEXT_LIMITS = {"name": 200, "brand": 100, "quantity": 50, "ingredients_text": 5000,
               "name_te": 200, "ingredients_te": 5000, "preservatives_text": 2000, "analysis_note": 500}
MULTILINE = ("ingredients_text", "ingredients_te", "preservatives_text")
SERVING_MAX = 5000.0
SOURCES = ("openfoodfacts", "user")
STATES = ("none", "processing", "needs_photo", "ready")
BARCODE_RE = re.compile(r"[0-9]{8,14}")
# text columns a USER may fill (only when empty) and the admin/MCP may overwrite
FILL_TEXT = ("name", "brand", "quantity", "ingredients_text", "name_te", "ingredients_te", "preservatives_text")

PRODUCTS_DDL = """CREATE TABLE IF NOT EXISTS products (
    barcode TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', brand TEXT, quantity TEXT, serving_size_g REAL,
    kcal_100g REAL, protein_100g REAL, carbs_100g REAL, fat_100g REAL, sugars_100g REAL, fiber_100g REAL,
    salt_100g REAL, sat_fat_100g REAL, ingredients_text TEXT,
    source TEXT NOT NULL DEFAULT 'user', created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
    name_te TEXT, ingredients_te TEXT, preservatives_text TEXT,
    analysis_state TEXT NOT NULL DEFAULT 'none', analysis_note TEXT, analysed_at TEXT,
    seen_count INTEGER NOT NULL DEFAULT 0)"""
# columns added in v0.13.0 (guarded ALTER TABLE for databases created before)
PRODUCTS_V13_COLS = (("name_te", "TEXT"), ("ingredients_te", "TEXT"), ("preservatives_text", "TEXT"),
                     ("analysis_state", "TEXT NOT NULL DEFAULT 'none'"), ("analysis_note", "TEXT"),
                     ("analysed_at", "TEXT"), ("seen_count", "INTEGER NOT NULL DEFAULT 0"))


class BadInput(Exception):
    pass


def valid_barcode(x) -> bool:
    return isinstance(x, str) and BARCODE_RE.fullmatch(x) is not None


def clean_text(x, field: str) -> Optional[str]:
    if x is None:
        return None
    if not isinstance(x, str):
        raise BadInput(f"{field} must be text")
    multiline = field in MULTILINE
    s = "".join(ch for ch in x if ch in "\n\t" and multiline or (ch >= " " and ch != "\x7f"))
    s = s.strip()
    if len(s) > TEXT_LIMITS[field]:
        raise BadInput(f"{field} is longer than {TEXT_LIMITS[field]} characters")
    return s or None


def clean_num(x, field: str, hi: float) -> Optional[float]:
    if x is None:
        return None
    if isinstance(x, bool) or not isinstance(x, (int, float)):
        raise BadInput(f"{field} must be a number")
    v = float(x)
    if v != v or v in (float("inf"), float("-inf")) or not 0 <= v <= hi:
        raise BadInput(f"{field} must be between 0 and {hi:g}")
    return v


def clean_product(body, partial: bool = False, admin: bool = False) -> dict:
    """Validate a product body (phone POST shape). -> {col: value}; with `partial` only the keys present.
    `admin` additionally accepts analysis_state / analysis_note. Raises BadInput. Barcode is NOT handled here.
    Telugu text (name_te, ingredients_te) is plain Unicode text under the same control-character rule."""
    if not isinstance(body, dict):
        raise BadInput("body must be a JSON object")
    out: dict = {}
    for f in ("name", "brand", "quantity", "ingredients_text", "name_te", "ingredients_te"):
        if f in body or not partial:
            out[f] = clean_text(body.get(f), f)
    # the public key is "preservatives"; "preservatives_text" (the column name) is accepted as an alias
    if "preservatives" in body or "preservatives_text" in body or not partial:
        raw = body["preservatives"] if "preservatives" in body else body.get("preservatives_text")
        out["preservatives_text"] = clean_text(raw, "preservatives_text")
    if "serving_size_g" in body or not partial:
        out["serving_size_g"] = clean_num(body.get("serving_size_g"), "serving_size_g", SERVING_MAX)
    nut = body.get("nutrients")
    if nut is not None and not isinstance(nut, dict):
        raise BadInput("nutrients must be an object")
    nut = nut or {}
    for k in NUTRIENT_KEYS:
        if k in nut or (not partial):
            out[NUTRIENT_COL[k]] = clean_num(nut.get(k), k, NUTRIENT_MAX[k])
    if "source" in body or not partial:
        s = body.get("source")
        out["source"] = s if s in SOURCES else "user"
    if admin:
        if "analysis_state" in body:
            st = body["analysis_state"]
            if st not in STATES:
                raise BadInput("analysis_state must be one of: " + ", ".join(STATES))
            out["analysis_state"] = st
        if "analysis_note" in body:
            out["analysis_note"] = clean_text(body["analysis_note"], "analysis_note")
    return out


def nutrition_empty(row) -> bool:
    return all(row[c] is None for c in NUTRIENT_COL.values())


def auto_state(c, barcode: str, has_photos: bool) -> None:
    """'none' -> 'processing' once a product has photos but no nutrition yet. Never touches other states."""
    if not has_photos:
        return
    r = c.execute("SELECT * FROM products WHERE barcode=?", (barcode,)).fetchone()
    if r is not None and r["analysis_state"] == "none" and nutrition_empty(r):
        c.execute("UPDATE products SET analysis_state='processing' WHERE barcode=?", (barcode,))


def admin_update(c, barcode: str, upd: dict, ts: str, has_photos: bool):
    """Apply an admin/MCP edit (already cleaned with admin=True, partial=True) with the state rules.
    Returns the new row, or None when the product does not exist. Raises BadInput on a rule violation:
    'needs_photo' needs a reason (analysis_note); 'ready' needs a nutrition table."""
    cur = c.execute("SELECT * FROM products WHERE barcode=?", (barcode,)).fetchone()
    if cur is None:
        return None
    upd = dict(upd)
    after_empty = all((upd[col] if col in upd else cur[col]) is None for col in NUTRIENT_COL.values())
    if "name" in upd and not upd["name"]:
        raise BadInput("name cannot be empty")
    if "analysis_state" in upd:
        st = upd["analysis_state"]
        if st == "needs_photo":
            note = upd["analysis_note"] if "analysis_note" in upd else (
                cur["analysis_note"] if cur["analysis_state"] == "needs_photo" else None)
            if not note:
                raise BadInput("needs_photo requires analysis_note (the reason shown to the user)")
            upd["analysis_note"] = note
        else:
            if st == "ready":
                if after_empty:
                    raise BadInput("cannot mark ready: the product has no nutrition values")
                upd["analysed_at"] = ts
            if "analysis_note" not in upd:
                upd["analysis_note"] = None
    elif cur["analysis_state"] == "none" and has_photos and after_empty:
        upd["analysis_state"] = "processing"
    if upd:
        sets = ",".join(f"{k}=?" for k in upd)
        c.execute(f"UPDATE products SET {sets}, updated_at=? WHERE barcode=?", list(upd.values()) + [ts, barcode])
    return c.execute("SELECT * FROM products WHERE barcode=?", (barcode,)).fetchone()
