"""Label parser for the server label reader (ADDENDUM F1.2). Standard library only, pure functions.

Moved from the F1.0 benchmark prototype (tools/label_bench/parse_label.py + combine.py) and cleaned up. The phone
gets its own pure-Dart parser (F1.1); this one reads the OCR boxes the label worker returns.

Input : OCR items [{box: [[x, y] x4], text, score}] from one label photo.
parse(items) -> {nutrition, serving, repairs, ingredients_raw, ingredients, additives, allergens, checks, lines,
                 printed_barcodes}
merge({role: parse(...)}) -> the F1.0 rule: agree = keep; only one photo has it = take it; disagree = take the value
                 of the photo whose self-checks all pass (if exactly one such value), else leave EMPTY and list the
                 field under `conflicts`. A field that is not found stays missing: nothing is ever guessed.
Barcode helpers (GS1 check digit, UPC-A <-> EAN-13 equivalence) live here too so products.py can share them."""
import math
import re
from typing import Dict, List, Optional

PARSER_VERSION = "f1.2-1"

# ------------------------------------------------------------------- GS1 barcodes
GS1_LENGTHS = (8, 12, 13, 14)


def gs1_ok(code) -> bool:
    """True when `code` is an EAN-8, UPC-A, EAN-13 or GTIN-14 with a correct GS1 mod-10 check digit."""
    if not isinstance(code, str) or not code.isdigit() or len(code) not in GS1_LENGTHS:
        return False
    body, check = code[:-1], int(code[-1])
    total = sum(int(d) * (3 if i % 2 == 0 else 1) for i, d in enumerate(reversed(body)))
    return (10 - total % 10) % 10 == check


def gs1_equivalent(code) -> Optional[str]:
    """The other spelling of the same GS1 number: a 12-digit UPC-A <-> the 13-digit EAN-13 with a leading 0
    (scanners report an EAN-13 that starts with 0 as a 12-digit UPC-A). None when there is no valid equivalent."""
    if not gs1_ok(code):
        return None
    if len(code) == 12:
        return "0" + code
    if len(code) == 13 and code.startswith("0"):
        return code[1:]
    return None


def printed_barcodes(lines: List[str]) -> List[str]:
    """Valid EAN-13 / UPC-A numbers printed under a barcode, found in OCR lines. Only lines that are almost all
    digits count (so a licence or phone number inside a sentence is ignored). An OCR run may glue a stray digit on
    (e.g. '8906144|5704807'): every 13- and 12-digit window of a 12-15 digit run is tried."""
    found: List[str] = []
    for ln in lines:
        s = ln.strip()
        if not s:
            continue
        digits = re.sub(r"[^0-9]", "", s)
        other = re.sub(r"[0-9\s|.\-:>]", "", s)
        if len(digits) < 12 or len(digits) > 15 or len(other) > 1:
            continue
        for w in (13, 12):
            for i in range(0, len(digits) - w + 1):
                cand = digits[i:i + w]
                if gs1_ok(cand) and cand not in found:
                    found.append(cand)
            if any(len(f) == 13 for f in found):
                break  # a 13-digit hit wins over its 12-digit fragments
    return found


def barcode_check(folder: str, printed: List[str]) -> dict:
    """Compare the product folder's barcode with the numbers printed on the label. Never renames anything."""
    eq = gs1_equivalent(folder)
    same = [p for p in printed if p == folder or p == eq]
    other = [p for p in printed if p not in same]
    out = {"barcode": folder, "check_digit_ok": gs1_ok(folder), "printed": printed,
           "matches_label": bool(same) if printed else None, "mismatch": bool(other) and not same}
    if out["mismatch"]:
        out["note"] = (f"the label shows {other[0]} but the product is stored as {folder}: the phone probably "
                       "mis-scanned the barcode (nothing was renamed)")
    elif printed and same:
        out["note"] = "the barcode printed on the label matches"
    elif not out["check_digit_ok"]:
        out["note"] = "the stored barcode fails the GS1 check digit (mis-scan or a shop code)"
    else:
        out["note"] = None
    return out


# ----------------------------------------------------------------------- geometry
def _geom(it: dict) -> dict:
    (x0, y0), (x1, y1), (x2, y2), (x3, y3) = it["box"]
    h = (math.hypot(x3 - x0, y3 - y0) + math.hypot(x2 - x1, y2 - y1)) / 2
    return {"text": it["text"], "score": it.get("score", 1.0),
            "lx": (x0 + x3) / 2, "ly": (y0 + y3) / 2,          # left-edge midpoint
            "rx": (x1 + x2) / 2, "ry": (y1 + y2) / 2,          # right-edge midpoint
            "cx": (x0 + x1 + x2 + x3) / 4, "cy": (y0 + y1 + y2 + y3) / 4,
            "ang": math.atan2(y1 - y0, x1 - x0), "h": max(h, 1.0)}


def build_lines(items: List[dict], max_gap_h: float = 6.0) -> List[dict]:
    """Rebuild text lines from boxes, angle-aware: box B continues the line of box A when B starts to the right of A
    and B's left edge lies close to A's centre line extended along A's own angle (tilted / gently curved labels)."""
    g = [_geom(it) for it in items if str(it.get("text", "")).strip()]
    n = len(g)
    best_next: list = [None] * n
    for i, a in enumerate(g):
        best, best_cost = None, 1e9
        for j, b in enumerate(g):
            if i == j:
                continue
            dx = b["lx"] - a["rx"]
            if dx < -0.6 * a["h"] or dx > max_gap_h * a["h"]:
                continue
            ey = a["ry"] + math.tan(a["ang"]) * (b["lx"] - a["rx"])
            dy = abs(b["ly"] - ey)
            tol = 0.55 * max(a["h"], b["h"])
            if dy > tol or abs(b["h"] - a["h"]) > 1.2 * max(a["h"], b["h"]):
                continue
            cost = max(dx, 0) / a["h"] + 2.5 * dy / tol
            if cost < best_cost:
                best, best_cost = j, cost
        best_next[i] = (best, best_cost) if best is not None else None
    pred: dict = {}
    for i, bn in enumerate(best_next):     # each box gets at most one predecessor: the cheapest link wins
        if bn is None:
            continue
        j, c = bn
        if j not in pred or c < pred[j][1]:
            pred[j] = (i, c)
    nxt = {i: j for j, (i, _c) in pred.items()}
    lines = []
    for i in range(n):
        if i in pred:
            continue
        chain, k, seen = [], i, set()
        while k is not None and k not in seen:
            seen.add(k)
            chain.append(g[k])
            k = nxt.get(k)
        lines.append(chain)
    used = {id(b) for ln in lines for b in ln}
    lines += [[b] for b in g if id(b) not in used]    # leftovers caught in cycles
    lines.sort(key=lambda ln: (ln[0]["ly"], ln[0]["lx"]))
    return [{"text": " ".join(b["text"] for b in ln), "boxes": ln} for ln in lines]


# -------------------------------------------------------------------- nutrition
def norm(s: str) -> str:
    return (s.replace("（", "(").replace("）", ")").replace("，", ",").replace("：", ":")
            .replace("|", " "))


NUM = r"(\d{1,4}(?:[.,]\d{1,3})?)"
# field -> label regex (case-insensitive, tolerant to typical OCR slips: dropped / swapped letters).
# Order matters for overlaps: added before total sugars, saturated/trans before fat.
FIELDS = [
    ("added_sugars_g", r"add[a-z]{0,2}\s*sug[a-z]{0,3}"),
    ("total_sugars_g", r"(?:t[a-z]{1,3}\s*)?sug[ae]?r?s?"),
    ("saturated_fat_g", r"s[a-z]{0,2}t?ur[a-z]{0,4}\s*(?:f?at)?|sat[a-z]{0,6}\s*f?at|saturates"),
    ("trans_fat_g", r"tr[ae]ns\s*f?at"),
    ("fat_g", r"(?:t[a-z]{1,3}l\s*)?fat"),
    ("cholesterol_mg", r"ch[a-z]{0,3}st[a-z]{0,4}"),
    ("sodium_mg", r"s[oa]d[a-z]{0,2}um"),
    ("carbohydrate_g", r"carb[a-z]{0,10}"),
    ("protein_g", r"pr[a-z]?t[eo][a-z]?in"),
    ("fibre_g", r"(?:dietary\s*)?fib(?:re|er)"),
    ("calcium_mg", r"c?a[a-z]?l?c?ium"),
    ("energy_kcal", r"en[a-z]?rgy"),
]
NUTRITION_FIELDS = tuple(f for f, _ in FIELDS)
RANGES = {"energy_kcal": 900, "fat_g": 100, "carbohydrate_g": 100, "protein_g": 100, "total_sugars_g": 100,
          "added_sugars_g": 100, "saturated_fat_g": 100, "trans_fat_g": 100, "sodium_mg": 40000,
          "cholesterol_mg": 3000, "calcium_mg": 3000, "fibre_g": 100}
ONLY_NUM = re.compile(r"^\s*" + NUM + r"\s*(?:g|mg|kcal|kj)?\s*$", re.I)


def _num(s: str) -> float:
    return float(s.replace(",", "."))


def _line_hits(low: str) -> list:
    hits = []
    for field, rx in FIELDS:
        for m in re.finditer(r"(?<![a-z])(?:" + rx + ")", low):
            hits.append((m.start(), m.end(), field))
    hits.sort(key=lambda h: (h[0], -(h[1] - h[0])))
    clean: list = []
    for h in hits:
        if clean and h[0] < clean[-1][1]:
            continue
        clean.append(h)
    return clean


def parse_nutrition_text(lines: List[dict]):
    """Each nutrient keyword takes the first non-% number after it (not past the next keyword and close to it), so
    the % RDA column is ignored. Works for tables and for paragraphs ('Energy 53.8 Kcal (1.3%), Protein 3.6 g')."""
    out: dict = {}
    src: dict = {}
    for li, ln in enumerate(lines):
        low = norm(ln["text"]).lower()
        if re.search(r"2[,.]?000\s*k?cal", low) or "contribution" in low or "recommended" in low:
            continue  # the RDA footnote
        clean = _line_hits(low)
        for k, (_s, e, field) in enumerate(clean):
            stop = clean[k + 1][0] if k + 1 < len(clean) else len(low)
            seg = low[e:stop]
            for m in re.finditer(NUM + r"\s*(%?)", seg):
                if m.start() > 22:
                    break  # the value must sit close to its label
                if m.group(2) == "%":
                    continue
                before = seg[:m.start()]
                if before.count("(") > before.count(")"):
                    continue  # inside an RDA bracket
                if field not in out:
                    out[field] = _num(m.group(1))
                    src[field] = (li, out[field])
                break
    return out, src


def parse_nutrition(lines: List[dict]):
    out, src = parse_nutrition_text(lines)
    # geometric fallback for table rows bent by bottle curvature: a label line with no value gets the closest orphan
    # number box in the value column (vertical distance up to 2 line heights)
    used = set()
    for _f, (li, val) in src.items():
        for b in lines[li]["boxes"]:
            if re.search(re.escape(str(val)).replace(r"\.", r"[.,]"), b["text"].replace(",", ".")) or \
               ONLY_NUM.match(norm(b["text"])):
                used.add(id(b))
    value_x = [b["lx"] for _f, (li, _v) in src.items() for b in lines[li]["boxes"][1:]
               if id(b) in used and ONLY_NUM.match(norm(b["text"]))]
    if value_x:
        vx = sorted(value_x)[len(value_x) // 2]
        orphans = [b for ln in lines for b in ln["boxes"]
                   if id(b) not in used and ONLY_NUM.match(norm(b["text"])) and abs(b["lx"] - vx) < 2.5 * b["h"]]
        for li, ln in enumerate(lines):
            low = norm(ln["text"]).lower()
            if re.search(r"\d", low) or len(low) > 30:
                continue
            hits = _line_hits(low)
            if len(hits) != 1 or hits[0][2] in out:
                continue
            lab = ln["boxes"][-1]
            cands = [b for b in orphans if id(b) not in used and b["lx"] > lab["rx"] - lab["h"]
                     and abs(b["cy"] - lab["cy"]) < 2.0 * lab["h"]]
            if not cands:
                continue
            b = min(cands, key=lambda b: abs(b["cy"] - lab["cy"]))
            used.add(id(b))
            out[hits[0][2]] = _num(ONLY_NUM.match(norm(b["text"])).group(1))
            src[hits[0][2]] = (li, out[hits[0][2]])
    return out, src


def parse_serving(lines: List[dict]) -> dict:
    """Serving size (g or ml), servings per pack and the column basis (per 100 g / per 100 ml) when printed."""
    out: dict = {}
    for ln in lines:
        low = norm(ln["text"]).lower()
        m = re.search(r"serv[a-z]{0,3}\s*size\s*[:\-]?\s*" + NUM + r"\s*(g|ml)\b", low)
        if m and "serving_size" not in out:
            out["serving_size"] = _num(m.group(1))
            out["serving_unit"] = m.group(2)
        m = re.search(r"(?:no\.?\s*of\s*)?serv[a-z]{0,4}\s*per\s*(?:pack|container|package|bottle)\s*[:\-]?\s*"
                      r"(?:approx\.?\s*)?(\d{1,3})\b", low)
        if m and "servings_per_pack" not in out:
            out["servings_per_pack"] = int(m.group(1))
        m = re.search(r"per\s*100\s*(g|ml)\b", low)
        if m and "basis" not in out:
            out["basis"] = "per 100 " + m.group(1)
    return out


# ------------------------------------------------------------------ ingredients
STOP_ING = re.compile(r"malt based|allergen|made from|nutrition|best before|store in|for suggestions|marketed|"
                      r"serve chilled|contains no alcohol|net quantity|fssai", re.I)


def split_top(s: str) -> List[str]:
    """Split an ingredient list on commas outside brackets; '&' between two words also separates."""
    s = re.sub(r"\s&\s", ",", s)
    parts, depth, cur = [], 0, ""
    for ch in s:
        if ch in "([":
            depth += 1
        elif ch in ")]":
            depth = max(0, depth - 1)
        if ch == "," and depth == 0:
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    parts.append(cur)
    return [p.strip(" .;:-") for p in parts if p.strip(" .;:-")]


def parse_ingredients(lines: List[dict]):
    texts = [norm(ln["text"]) for ln in lines]
    start = None
    for i, t in enumerate(texts):
        m = re.search(r"ingred[il1]ents?\s*[:;.]?", t, re.I)
        if m:
            start = i
            break
    if start is None:
        return None, []
    i0 = start
    kb = next((b for b in lines[i0]["boxes"] if re.search(r"ingred", norm(b["text"]), re.I)), lines[i0]["boxes"][0])
    left_x, h = kb["lx"], kb["h"]
    block = [lines[i0]["boxes"][lines[i0]["boxes"].index(kb):]]
    j = i0 + 1
    while j < len(lines) and j < i0 + 16:
        b0 = lines[j]["boxes"][0]
        if b0["ly"] < kb["ly"] or abs(b0["lx"] - left_x) > 4 * h:
            j += 1
            continue  # another column / above
        if STOP_ING.search(norm(b0["text"])):
            break
        block.append(lines[j]["boxes"])
        j += 1
    # a second text column: >= 2 lines that have a NON-first box starting at about the same x
    starts = sorted((b["lx"], li) for li, bl in enumerate(block) for b in bl[1:])
    boundary = None
    for a in range(len(starts)):
        same = {li for x, li in starts if abs(x - starts[a][0]) < 1.0 * h}
        if len(same) >= 2 and starts[a][0] > left_x + 6 * h:
            boundary = starts[a][0] if boundary is None else min(boundary, starts[a][0])
    chunk = [norm(" ".join(b["text"] for b in bl if boundary is None or b["lx"] < boundary - 0.5 * h))
             for bl in block]
    chunk[0] = re.sub(r"^.*?ingred[il1]ents?\s*[:;.]?", "", chunk[0], flags=re.I)
    raw = " ".join(chunk)
    m = STOP_ING.search(raw)
    if m:
        raw = raw[:m.start()]
    raw = re.sub(r"\s+", " ", raw).strip()
    return (raw or None), split_top(raw)


def additives_of(ings_raw: Optional[str]) -> List[str]:
    """INS / E numbers, e.g. 'INS 330', 'INS 999(i)', 'E211'."""
    if not ings_raw:
        return []
    return sorted({re.sub(r"\s+", " ", m.group(0).upper())
                   for m in re.finditer(r"\b(?:INS|E)\s?\d{3,4}[a-z]?(?:\s?\([ivx]+\))?", ings_raw, re.I)})


ALLERGEN_VOCAB = ["wheat", "barley", "rye", "oats", "gluten", "milk", "egg", "fish", "crustacean", "shellfish",
                  "peanut", "nut", "soy", "soya", "sesame", "mustard", "celery", "sulphite", "lupin", "mollusc"]


def allergens_of(lines: List[dict]) -> List[str]:
    """Words of the allergen list that follow 'Contains' (not 'contains no ...')."""
    al = set()
    for ln in lines:
        t = norm(ln["text"]).lower()
        for m in re.finditer(r"contains\s*:?\s*(.{0,40})", t):
            window = m.group(1)
            if window.startswith("no "):
                continue
            window = re.split(r"[.|;]|  ", window)[0]
            for v in ALLERGEN_VOCAB:
                if re.search(r"\b" + v + r"s?\b", window):
                    al.add(v)
    return sorted(al)


# ------------------------------------------------------------------ self-checks
def self_checks(n: Dict[str, float]) -> List[dict]:
    """ok = True / False / None (cannot check). A failed check flags a SUSPECT value; it never changes it."""
    res = []
    P, C, F, E = n.get("protein_g"), n.get("carbohydrate_g"), n.get("fat_g"), n.get("energy_kcal")
    if None not in (P, C, F, E):
        calc = 4 * P + 4 * C + 9 * F
        tol = max(0.15 * max(E, calc), 8.0)
        res.append({"check": "energy_vs_macros", "ok": abs(calc - E) <= tol,
                    "detail": f"energy {E:g} vs 4P+4C+9F = {calc:.1f}"})
    else:
        res.append({"check": "energy_vs_macros", "ok": None, "detail": "missing input"})
    if n.get("total_sugars_g") is not None and C is not None:
        res.append({"check": "sugars<=carbohydrate", "ok": n["total_sugars_g"] <= C + 0.05,
                    "detail": f"{n['total_sugars_g']:g} <= {C:g}"})
    if n.get("added_sugars_g") is not None and n.get("total_sugars_g") is not None:
        res.append({"check": "added<=total_sugars", "ok": n["added_sugars_g"] <= n["total_sugars_g"] + 0.05,
                    "detail": f"{n['added_sugars_g']:g} <= {n['total_sugars_g']:g}"})
    if n.get("saturated_fat_g") is not None and F is not None:
        res.append({"check": "saturated<=fat", "ok": n["saturated_fat_g"] <= F + 0.05,
                    "detail": f"{n['saturated_fat_g']:g} <= {F:g}"})
    for k, mx in RANGES.items():
        if k in n and not (0 <= n[k] <= mx):
            res.append({"check": f"range_{k}", "ok": False, "detail": f"{n[k]:g} outside 0..{mx}"})
    return res


def checks_pass(checks: List[dict]) -> bool:
    return all(c["ok"] is not False for c in checks)


def repair(n: dict) -> List[str]:
    """One cheap, flagged repair: energy disagrees with the macros but /10 agrees (a lost decimal point: 408 -> 40.8)."""
    notes = []
    P, C, F, E = n.get("protein_g"), n.get("carbohydrate_g"), n.get("fat_g"), n.get("energy_kcal")
    if None not in (P, C, F, E):
        calc = 4 * P + 4 * C + 9 * F
        if abs(calc - E) > max(0.15 * calc, 8) and abs(calc - E / 10) <= max(0.05 * calc, 1):
            n["energy_kcal"] = E / 10
            notes.append(f"energy {E:g} -> {E / 10:g} (decimal point lost)")
    return notes


# ------------------------------------------------------------------- one photo
def clean_items(items) -> List[dict]:
    """Defensive copy of worker output: boxes of 4 numeric points, text <= 500 chars, at most 5000 items."""
    out = []
    if not isinstance(items, list):
        return out
    for it in items[:5000]:
        try:
            box = [[float(p[0]), float(p[1])] for p in it["box"]]
            if len(box) != 4 or not all(math.isfinite(v) for p in box for v in p):
                continue
            text = str(it["text"])[:500]
            score = float(it.get("score", 1.0))
        except (KeyError, TypeError, ValueError, IndexError):
            continue
        out.append({"box": box, "text": text, "score": round(score, 3) if math.isfinite(score) else 0.0})
    return out


def parse(items) -> dict:
    items = clean_items(items)
    lines = build_lines(items)
    nut, _src = parse_nutrition(lines)
    repairs = repair(nut)
    ing_raw, ings = parse_ingredients(lines)
    texts = [ln["text"] for ln in lines]
    # printed barcodes: single boxes first (a rebuilt line may glue the digits under the bars to unrelated words)
    return {"nutrition": nut, "serving": parse_serving(lines), "repairs": repairs,
            "ingredients_raw": ing_raw, "ingredients": ings, "additives": additives_of(ing_raw),
            "allergens": allergens_of(lines), "checks": self_checks(nut), "lines": texts,
            "printed_barcodes": printed_barcodes([it["text"] for it in items] + texts)}


# ------------------------------------------------------------------- merge
def merge(per_photo: Dict[str, dict]) -> dict:
    """Merge the parsed results of a product's label photos (F1.0 rule, see module doc)."""
    roles = [r for r in per_photo if isinstance(per_photo[r], dict)]
    passes = {r: checks_pass(per_photo[r].get("checks") or []) for r in roles}
    nutrition, conflicts, sources = {}, [], {}
    for f in NUTRITION_FIELDS:
        vals = {r: per_photo[r]["nutrition"][f] for r in roles if per_photo[r].get("nutrition", {}).get(f) is not None}
        if not vals:
            continue
        distinct = []
        for v in vals.values():
            if not any(abs(v - d) < 1e-6 for d in distinct):
                distinct.append(v)
        if len(distinct) == 1:
            nutrition[f] = distinct[0]
            sources[f] = sorted(vals)
            continue
        good = []
        for r, v in vals.items():
            if passes[r] and not any(abs(v - g) < 1e-6 for g in good):
                good.append(v)
        if len(good) == 1:
            nutrition[f] = good[0]
            sources[f] = sorted(r for r, v in vals.items() if abs(v - good[0]) < 1e-6)
        else:
            conflicts.append({"field": f, "values": vals})
    # ingredients: the longest list read (a light-on-pattern photo often misses the heading entirely)
    best = max(roles, key=lambda r: (len(per_photo[r].get("ingredients") or []), r), default=None)
    serving: dict = {}
    for r in roles:
        for k, v in (per_photo[r].get("serving") or {}).items():
            serving.setdefault(k, v)
    printed: List[str] = []
    for r in roles:
        for p in per_photo[r].get("printed_barcodes") or []:
            if p not in printed:
                printed.append(p)
    return {"nutrition": nutrition, "conflicts": conflicts, "sources": sources, "serving": serving,
            "ingredients_raw": per_photo[best].get("ingredients_raw") if best else None,
            "ingredients": list(per_photo[best].get("ingredients") or []) if best else [],
            "additives": sorted({a for r in roles for a in per_photo[r].get("additives") or []}),
            "allergens": sorted({a for r in roles for a in per_photo[r].get("allergens") or []}),
            "checks": self_checks(nutrition), "printed_barcodes": printed}


# ------------------------------------------------- comparison with stored values
# products table key (per 100 g) -> label field; salt is compared through sodium (salt g = sodium mg * 2.5 / 1000)
DB_TO_LABEL = {"kcal": "energy_kcal", "protein": "protein_g", "carbs": "carbohydrate_g", "fat": "fat_g",
               "sugars": "total_sugars_g", "fiber": "fibre_g", "sat_fat": "saturated_fat_g", "salt": "sodium_mg"}


def _close(a: float, b: float) -> bool:
    return abs(a - b) <= max(0.02 * max(abs(a), abs(b)), 0.05)


def compare(stored: Dict[str, Optional[float]], server: Dict[str, float]) -> Dict[str, dict]:
    """Per products-table key: agree / differ / only_stored / only_server (both missing: left out)."""
    out = {}
    for k, f in DB_TO_LABEL.items():
        a = stored.get(k)
        b = server.get(f)
        if b is not None and k == "salt":
            b = round(b * 2.5 / 1000, 4)
        if a is None and b is None:
            continue
        verdict = ("only_server" if a is None else "only_stored" if b is None
                   else "agree" if _close(float(a), float(b)) else "differ")
        out[k] = {"stored": a, "server": b, "verdict": verdict}
    return out
