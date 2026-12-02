"""First-pass label parser prototype (ADDENDUM F1 design 1, Python sketch of the later pure-Dart parser).

Input : OCR items [{box:[[x,y]x4], text, score}] from any engine.
Output: {"nutrition": {field: value}, "serving": {...}, "ingredients": [...], "additives": [...],
         "allergens": [...], "checks": [...], "lines": [...]}

Steps
 1. Re-build text lines from boxes, angle-aware: a box B continues the line of box A when B starts to the
    right of A and B's centre lies close to A's centre-line extended along A's own angle. Works for
    tilted and gently curved labels where plain y-sorting mixes rows.
 2. Nutrition: for every line, find nutrient keywords and the first number after them that is not a %
    (so the %RDA column is ignored). Works for tables ("Energy (Kcal) 40.8 6.73%") and paragraphs
    ("Energy 53.8 Kcal (1.3%), Protein 3.6 g ...").
 3. Ingredients: text after 'INGREDIENTS' until a stop phrase, split on commas outside brackets;
    INS/E numbers flagged; 'Contains X' allergens.
 4. Self-checks: energy vs 4P+4C+9F, sugars <= carbohydrate, added <= total sugars, saturated <= fat,
    plausible ranges. A field that is not found stays missing (never guessed).
"""
import math
import re

# ---------------------------------------------------------------- geometry
def _geom(it):
    b = it["box"]
    (x0, y0), (x1, y1), (x2, y2), (x3, y3) = b
    ang = math.atan2(y1 - y0, x1 - x0)
    h = (math.hypot(x3 - x0, y3 - y0) + math.hypot(x2 - x1, y2 - y1)) / 2
    return {
        "text": it["text"], "score": it.get("score", 1.0),
        "lx": (x0 + x3) / 2, "ly": (y0 + y3) / 2,   # left-edge midpoint
        "rx": (x1 + x2) / 2, "ry": (y1 + y2) / 2,   # right-edge midpoint
        "cx": (x0 + x1 + x2 + x3) / 4, "cy": (y0 + y1 + y2 + y3) / 4,
        "ang": ang, "h": max(h, 1.0),
    }


def build_lines(items, max_gap_h=6.0):
    g = [_geom(it) for it in items if it["text"].strip()]
    n = len(g)
    best_next = [None] * n
    for i, a in enumerate(g):
        best, best_cost = None, 1e9
        for j, b in enumerate(g):
            if i == j:
                continue
            dx = b["lx"] - a["rx"]
            if dx < -0.6 * a["h"] or dx > max_gap_h * a["h"]:
                continue
            # where A's centre-line would be at B's left edge
            ey = a["ry"] + math.tan(a["ang"]) * (b["lx"] - a["rx"])
            dy = abs(b["ly"] - ey)
            tol = 0.55 * max(a["h"], b["h"])
            if dy > tol:
                continue
            if abs(b["h"] - a["h"]) > 1.2 * max(a["h"], b["h"]):
                continue
            cost = max(dx, 0) / a["h"] + 2.5 * dy / tol
            if cost < best_cost:
                best, best_cost = j, cost
        best_next[i] = (best, best_cost) if best is not None else None
    # each box gets at most one predecessor: keep the cheapest link
    pred = {}
    for i, bn in enumerate(best_next):
        if bn is None:
            continue
        j, c = bn
        if j not in pred or c < pred[j][1]:
            pred[j] = (i, c)
    nxt = {i: j for j, (i, c) in pred.items()}
    has_pred = set(pred.keys())
    lines = []
    for i in range(n):
        if i in has_pred:
            continue
        chain, k, seen = [], i, set()
        while k is not None and k not in seen:
            seen.add(k)
            chain.append(g[k])
            k = nxt.get(k)
        lines.append(chain)
    # leftovers caught in cycles
    used = {id(b) for ln in lines for b in ln}
    for b in g:
        if id(b) not in used:
            lines.append([b])
    # order lines top->bottom by first box y
    lines.sort(key=lambda ln: (ln[0]["ly"], ln[0]["lx"]))
    return [{"text": " ".join(b["text"] for b in ln), "boxes": ln} for ln in lines]


# ---------------------------------------------------------------- normalisation
def norm(s):
    s = s.replace("（", "(").replace("）", ")").replace("，", ",").replace("：", ":")
    s = s.replace("|", " ")
    return s


NUM = r"(\d{1,4}(?:[.,]\d{1,3})?)"
# field -> regex for the label (case-insensitive, tolerant to missing spaces)
FIELDS = [  # tolerant to typical OCR slips (dropped / swapped letters)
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


def _num(s):
    return float(s.replace(",", "."))


ONLY_NUM = re.compile(r"^\s*" + NUM + r"\s*(?:g|mg|kcal|kj)?\s*$", re.I)


def _line_hits(low):
    hits = []
    for field, rx in FIELDS:
        for m in re.finditer(r"(?<![a-z])(?:" + rx + ")", low):
            hits.append((m.start(), m.end(), field))
    hits.sort(key=lambda h: (h[0], -(h[1] - h[0])))
    clean = []
    for h in hits:
        if clean and h[0] < clean[-1][1]:
            continue
        clean.append(h)
    return clean


def parse_nutrition(lines):
    out, src = parse_nutrition_text(lines)
    # geometric fallback for table rows bent by bottle curvature: a label line with no value gets the
    # closest orphan number box in the value column (vertical distance up to 2 line heights)
    used = set()
    for f, (li, val) in src.items():
        for b in lines[li]["boxes"]:
            if re.search(re.escape(str(val)).replace(r"\.", r"[.,]"), b["text"].replace(",", ".")) or \
               ONLY_NUM.match(norm(b["text"])):
                used.add(id(b))
    value_x = [b["lx"] for f, (li, v) in src.items() for b in lines[li]["boxes"][1:]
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


def parse_nutrition_text(lines):
    out, src = {}, {}
    text_lines = [norm(l["text"]) for l in lines]
    # stop before the RDA footnote ("2000 kcal Energy", "per serve percentage ...")
    for li, t in enumerate(text_lines):
        low = t.lower()
        if re.search(r"2[,.]?000\s*k?cal", low) or "contribution" in low or "recommended" in low:
            continue
        # walk through the line; each keyword takes the first non-% number after it,
        # but not past the next keyword
        hits = []
        for field, rx in FIELDS:
            for m in re.finditer(r"(?<![a-z])(?:" + rx + ")", low):
                hits.append((m.start(), m.end(), field))
        # resolve overlaps: prefer longer / earlier-listed (added before total, saturated before fat)
        hits.sort(key=lambda h: (h[0], -(h[1] - h[0])))
        clean = []
        for h in hits:
            if clean and h[0] < clean[-1][1]:
                continue
            clean.append(h)
        for k, (s, e, field) in enumerate(clean):
            stop = clean[k + 1][0] if k + 1 < len(clean) else len(low)
            seg = low[e:stop]
            for m in re.finditer(NUM + r"\s*(%?)", seg):
                if m.start() > 22:
                    break  # value must sit close to its label
                if m.group(2) == "%":
                    continue
                # skip numbers glued inside a bracket like "(1.3" when the % was lost? keep simple
                before = seg[:m.start()]
                if before.count("(") > before.count(")"):
                    continue  # inside an RDA bracket
                val = _num(m.group(1))
                if field not in out:
                    out[field] = val
                    src[field] = (li, val)
                break
    return out, src


STOP_ING = re.compile(r"malt based|allergen|made from|nutrition|best before|store in|for suggestions|marketed|"
                      r"serve chilled|contains no alcohol|net quantity|fssai", re.I)


def split_top(s):
    s = re.sub(r"\s&\s", ",", s)  # 'Milk & Active Lactic Cultures' = two ingredients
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


def parse_ingredients(lines):
    texts = [norm(l["text"]) for l in lines]
    start = None
    for i, t in enumerate(texts):
        m = re.search(r"ingred[il1]ents?\s*[:;.]?", t, re.I)
        if m:
            start = (i, m.end())
            break
    if start is None:
        return None, []
    i0, off = start
    # first box of the INGREDIENTS line that contains the keyword
    kb = next((b for b in lines[i0]["boxes"] if re.search(r"ingred", norm(b["text"]), re.I)), lines[i0]["boxes"][0])
    left_x, h = kb["lx"], kb["h"]
    block = [lines[i0]["boxes"][lines[i0]["boxes"].index(kb):]]
    j = i0 + 1
    while j < len(lines) and j < i0 + 16:
        ln = lines[j]
        b0 = ln["boxes"][0]
        if b0["ly"] < kb["ly"] or abs(b0["lx"] - left_x) > 4 * h:
            j += 1
            continue  # other column / above
        if STOP_ING.search(norm(b0["text"])):
            break
        block.append(ln["boxes"])
        j += 1
    # column boundary: >=2 lines that have a NON-first box starting at about the same x
    starts = sorted((b["lx"], li) for li, bl in enumerate(block) for b in bl[1:])
    boundary = None
    for a in range(len(starts)):
        same = {li for x, li in starts if abs(x - starts[a][0]) < 1.0 * h}
        if len(same) >= 2 and starts[a][0] > left_x + 6 * h:
            boundary = starts[a][0] if boundary is None else min(boundary, starts[a][0])
    chunk = []
    for bl in block:
        keep = [b for b in bl if boundary is None or b["lx"] < boundary - 0.5 * h]
        t = norm(" ".join(b["text"] for b in keep))
        chunk.append(t)
    chunk[0] = re.sub(r"^.*?ingred[il1]ents?\s*[:;.]?", "", chunk[0], flags=re.I)
    raw = " ".join(chunk)
    m = STOP_ING.search(raw)
    if m:
        raw = raw[:m.start()]
    raw = re.sub(r"\s+", " ", raw).strip()
    # cut at a full stop that ends the list (e.g. "Cultures. Made from")
    return raw, split_top(raw)


def additives_of(ings_raw):
    if not ings_raw:
        return []
    return sorted(set(re.sub(r"\s+", " ", m.group(0).upper())
                      for m in re.finditer(r"\b(?:INS|E)\s?\d{3,4}[a-z]?(?:\s?\([ivx]+\))?", ings_raw, re.I)))


ALLERGEN_VOCAB = ["wheat", "barley", "rye", "oats", "gluten", "milk", "egg", "fish", "crustacean", "shellfish",
                  "peanut", "nut", "soy", "soya", "sesame", "mustard", "celery", "sulphite", "lupin", "mollusc"]


def allergens_of(lines):
    al = []
    for l in lines:
        t = norm(l["text"]).lower()
        for m in re.finditer(r"contains\s*:?\s*(.{0,40})", t):
            window = m.group(1)
            if window.startswith("no "):
                continue
            # only the words right after 'contains' up to a separator
            window = re.split(r"[.|;]|  ", window)[0]
            for v in ALLERGEN_VOCAB:
                if re.search(r"\b" + v + r"s?\b", window):
                    al.append(v)
    return sorted(set(al))


def self_checks(n):
    res = []
    P, C, F = n.get("protein_g"), n.get("carbohydrate_g"), n.get("fat_g")
    E = n.get("energy_kcal")
    if None not in (P, C, F, E):
        calc = 4 * P + 4 * C + 9 * F
        tol = max(0.15 * max(E, calc), 8.0)
        res.append(("energy_vs_macros", abs(calc - E) <= tol, f"energy {E} vs 4P+4C+9F={calc:.1f}"))
    else:
        res.append(("energy_vs_macros", None, "missing input"))
    if n.get("total_sugars_g") is not None and C is not None:
        res.append(("sugars<=carb", n["total_sugars_g"] <= C + 0.05, f"{n['total_sugars_g']} <= {C}"))
    if n.get("added_sugars_g") is not None and n.get("total_sugars_g") is not None:
        res.append(("added<=total", n["added_sugars_g"] <= n["total_sugars_g"] + 0.05,
                    f"{n['added_sugars_g']} <= {n['total_sugars_g']}"))
    if n.get("saturated_fat_g") is not None and F is not None:
        res.append(("sat<=fat", n["saturated_fat_g"] <= F + 0.05, f"{n['saturated_fat_g']} <= {F}"))
    ranges = {"energy_kcal": 900, "fat_g": 100, "carbohydrate_g": 100, "protein_g": 100, "total_sugars_g": 100,
              "added_sugars_g": 100, "saturated_fat_g": 100, "trans_fat_g": 100, "sodium_mg": 40000,
              "cholesterol_mg": 3000, "calcium_mg": 3000, "fibre_g": 100}
    for k, mx in ranges.items():
        if k in n and not (0 <= n[k] <= mx):
            res.append((f"range_{k}", False, f"{n[k]} outside 0..{mx}"))
    return res


def repair(n, src):
    """Very cheap repair using the self-checks: if energy disagrees with the macros but a decimal point
    was obviously dropped (e.g. 408 for 40.8) and /10 makes it agree, take it. Flagged, never silent."""
    notes = []
    P, C, F, E = n.get("protein_g"), n.get("carbohydrate_g"), n.get("fat_g"), n.get("energy_kcal")
    if None not in (P, C, F, E):
        calc = 4 * P + 4 * C + 9 * F
        if abs(calc - E) > max(0.15 * calc, 8) and abs(calc - E / 10) <= max(0.05 * calc, 1):
            n["energy_kcal"] = E / 10
            notes.append(f"energy {E} -> {E / 10} (decimal point lost)")
    return notes


def parse(items):
    lines = build_lines(items)
    nut, src = parse_nutrition(lines)
    notes = repair(nut, src)
    ing_raw, ings = parse_ingredients(lines)
    return {
        "nutrition": nut,
        "repairs": notes,
        "ingredients_raw": ing_raw,
        "ingredients": ings,
        "additives": additives_of(ing_raw),
        "allergens": allergens_of(lines),
        "checks": [list(c) for c in self_checks(nut)],
        "lines": [l["text"] for l in lines],
    }
