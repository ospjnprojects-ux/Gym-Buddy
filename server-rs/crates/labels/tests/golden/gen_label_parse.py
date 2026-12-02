"""Golden vectors for the Rust port of server/label_parse.py (gb-labels tests/golden.rs).

usage (from the repo root):
    server\\.venv\\Scripts\\python.exe -I server-rs\\crates\\labels\\tests\\golden\\gen_label_parse.py . \\
        server-rs\\crates\\labels\\tests\\golden\\label_parse.json
Inputs: the OCR outputs in tools/label_bench/raw (when present) plus seeded synthetic label layouts."""
import json
import math
import random
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]).resolve()
OUT = Path(sys.argv[2])
sys.path.insert(0, str(ROOT / "server"))
import label_parse as LP  # noqa: E402

rnd = random.Random(20261202)


def compact_items(items):
    return [{"box": it["box"], "text": it["text"], "score": it.get("score", 1.0)} for it in items]


# ------------------------------------------------------------------ real OCR outputs
real = []
raw = ROOT / "tools" / "label_bench" / "raw"
groups = {}
if raw.is_dir():
    for p in sorted(raw.glob("*.json")):
        if "dryrun" in p.name or "timing" in p.name:
            continue
        d = json.loads(p.read_text(encoding="utf-8"))
        items = compact_items(d.get("items") or [])
        parsed = LP.parse(items)
        real.append({"name": p.stem, "items": items, "parse": parsed})
        base, role = p.stem.rsplit("_", 1)   # engine__variant__barcode_role
        groups.setdefault(base, {})[role] = parsed

merges = []
for base, roles in sorted(groups.items()):
    bc = base.rsplit("__", 1)[1]
    per = {}
    for r in ("nutrition", "ingredients"):
        if r in roles:
            per[r] = dict(roles[r], seconds=None, size=None)
    m = LP.merge(per)
    stored = {"kcal": 60, "protein": 3.2, "carbs": None, "fat": 1.5, "sugars": 7.0, "fiber": None,
              "sat_fat": 0.9, "salt": 0.12}
    merges.append({"name": base, "roles": list(per), "barcode": bc, "merge": m,
                   "barcode_check": LP.barcode_check(bc, m["printed_barcodes"]),
                   "stored": stored, "compare": LP.compare(stored, m["nutrition"])})

# ------------------------------------------------------------------ synthetic layouts
LABELS = {
    "energy_kcal": ["Energy", "Enrgy", "ENERGY (kcal)", "Energy value", "Enargy"],
    "protein_g": ["Protein", "Protien", "Proteln", "PROTEIN"],
    "carbohydrate_g": ["Carbohydrate", "Total Carbohydrates", "Carbs", "CARBOHYDRATE"],
    "total_sugars_g": ["Total Sugars", "Sugars", "Sugar", "of which sugars", "Tota1 Sugars"],
    "added_sugars_g": ["Added Sugars", "Add Sugar", "Addd Sugars"],
    "fat_g": ["Total Fat", "Fat", "Totl Fat", "FAT"],
    "saturated_fat_g": ["Saturated Fat", "Saturates", "Sat Fat", "Satureted fat", "Sturated Fat"],
    "trans_fat_g": ["Trans Fat", "Trens fat", "Transfat"],
    "cholesterol_mg": ["Cholesterol", "Cholestrol", "Chlsterol"],
    "sodium_mg": ["Sodium", "Sadium", "Sodum", "SODIUM"],
    "fibre_g": ["Dietary Fibre", "Fiber", "Fibre"],
    "calcium_mg": ["Calcium", "Calclum", "Calcum"],
}
UNITS = {"energy_kcal": ["kcal", "Kcal", ""], "sodium_mg": ["mg", ""], "cholesterol_mg": ["mg"],
         "calcium_mg": ["mg"]}
ING_WORDS = ["Water", "Sugar", "Milk Solids", "Wheat Flour (Maida)", "Edible Vegetable Oil (Palm)", "Salt",
             "Acidity Regulator (INS 330)", "Preservative (E211)", "Emulsifier (INS 322(i))", "Cocoa Solids (5%)",
             "Natural Flavours", "Stabilizer (INS 412, INS 415)", "Raising Agents [INS 500(ii), INS 503(ii)]",
             "Soy Lecithin", "Barley Malt Extract", "Thickener (E1422)", "Peanuts", "Sesame", "Mustard"]


def num_text():
    v = rnd.choice([rnd.randint(0, 999), round(rnd.uniform(0, 120), rnd.choice([1, 2])), round(rnd.uniform(0, 9), 3)])
    s = str(v)
    if rnd.random() < 0.15:
        s = s.replace(".", ",")
    if rnd.random() < 0.03:
        s = "".join(chr(0x966 + int(c)) if c.isdigit() else c for c in s)   # Devanagari digits
    return s


def ean():
    body = "".join(str(rnd.randint(0, 9)) for _ in range(12))
    total = sum(int(d) * (3 if i % 2 == 0 else 1) for i, d in enumerate(reversed(body)))
    good = body + str((10 - total % 10) % 10)
    if rnd.random() < 0.2:
        good = good[:-1] + str((int(good[-1]) + 1) % 10)
    if rnd.random() < 0.3:
        good = good[1:]   # 12 digits (UPC-A style)
    return good


def box(x, y, w, h, ang):
    pts = [(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
    c, s = math.cos(ang), math.sin(ang)
    out = []
    for px, py in pts:
        jx, jy = rnd.uniform(-1.5, 1.5), rnd.uniform(-1.5, 1.5)
        out.append([round(px * c - py * s + jx, 1), round(px * s + py * c + jy, 1)])
    return out


class Layout:
    def __init__(self):
        self.h = rnd.uniform(18, 40)
        self.ang = rnd.uniform(-0.08, 0.08)
        self.cw = self.h * 0.55
        self.items = []
        self.y = rnd.uniform(20, 80)

    def put(self, text, x, yy):
        self.items.append({"box": box(x, yy, max(len(text), 1) * self.cw, self.h, self.ang), "text": text,
                           "score": round(rnd.uniform(0.5, 1.0), 3)})

    def row(self, parts, x0=40.0):
        x = x0
        for t, gap in parts:
            self.put(t, x, self.y)
            x += len(t) * self.cw + gap
        self.y += self.h * rnd.uniform(1.25, 1.8)


def make_case():
    L = Layout()
    h, cw = L.h, L.cw
    style = rnd.random()
    if rnd.random() < 0.5:
        L.row([(rnd.choice(["NUTRITION INFORMATION", "Nutrition Facts", "Nutritional Information (Approx)"]), 10)])
        if rnd.random() < 0.6:
            L.row([(rnd.choice(["Per 100 g", "per 100ml", "Per 100 g Per Serve (30g)", "per 100 ml %RDA*"]), 10)])
    fields = rnd.sample(list(LABELS), rnd.randint(3, len(LABELS)))
    if style < 0.6:   # table
        valx = 40 + rnd.uniform(9, 14) * cw
        for f in fields:
            lab = rnd.choice(LABELS[f])
            val = num_text()
            unit = rnd.choice(UNITS.get(f, ["g", "g", ""]))
            r = rnd.random()
            if r < 0.35:
                L.row([(lab, 20), (f"{val} {unit}".strip(), 30)]
                      + ([(f"{rnd.randint(1, 40)}%", 0)] if rnd.random() < 0.5 else []))
            elif r < 0.55:   # value in its own column box, possibly a little off the row
                L.put(lab, 40, L.y)
                L.put(f"{val}{unit}" if rnd.random() < 0.7 else val, valx, L.y + rnd.uniform(-0.8, 0.8) * h)
                if rnd.random() < 0.4:
                    L.put(f"({rnd.randint(1, 30)}%)", valx + 8 * cw, L.y)
                L.y += h * rnd.uniform(1.25, 1.8)
            elif r < 0.7:
                L.row([(f"{lab} {val}{unit} ({rnd.randint(1, 30)}%)", 0)])
            elif r < 0.8:
                L.row([(f"{lab}: ({rnd.randint(1, 30)}%) {val} {unit}", 0)])
            elif r < 0.9:
                L.row([(f"{lab}|{val}|{unit}", 0)])
            else:   # label only (value far off) -> geometric fallback has to find an orphan
                L.put(lab, 40, L.y)
                if rnd.random() < 0.7:
                    L.put(val, valx, L.y + rnd.uniform(-1.5, 1.5) * h)
                L.y += h * rnd.uniform(1.25, 1.8)
    else:   # paragraph
        parts = []
        for f in fields:
            parts.append(f"{rnd.choice(LABELS[f])} {num_text()} {rnd.choice(UNITS.get(f, ['g']))}"
                         + (f" ({rnd.uniform(0, 20):.1f}%)" if rnd.random() < 0.5 else ""))
        text = ", ".join(parts)
        while text:
            cut = rnd.randint(25, 60)
            L.row([(text[:cut], 0)])
            text = text[cut:]
    if rnd.random() < 0.4:
        L.row([("*Percent Daily Values are based on a 2,000 kcal diet", 0)])
    if rnd.random() < 0.6:
        L.row([(rnd.choice(["Serving Size: ", "Serve size ", "SERVING SIZE - "]) + f"{rnd.randint(5, 250)} "
                + rnd.choice(["g", "ml", "gm"]), 10)])
    if rnd.random() < 0.5:
        L.row([(rnd.choice(["Servings per pack: ", "No. of servings per container approx. ", "Serves per bottle "])
                + str(rnd.randint(1, 30)), 10)])
    if rnd.random() < 0.7:   # ingredients block, sometimes with a second column
        words = rnd.sample(ING_WORDS, rnd.randint(2, 9))
        text = rnd.choice(["INGREDIENTS: ", "Ingredients ", "lngredients: ", "Ingredient; ", "Ingred1ents. "]) + \
            ", ".join(words) + rnd.choice([".", "", " & Salt."])
        second = rnd.random() < 0.3
        while text:
            cut = rnd.randint(20, 45)
            chunk, text = text[:cut], text[cut:]
            L.row([(chunk, 0)])
            if second:
                L.put(rnd.choice(["Best before 6 months", "Store in a cool place", "MRP Rs 40", "Net Qty 200 g"]),
                      40 + 30 * cw, L.y - h * 1.5)
        if rnd.random() < 0.6:
            L.row([(rnd.choice(["Allergen information: Contains milk, wheat & soy.",
                                "CONTAINS: Peanuts; may contain traces of nuts", "Contains no added preservatives",
                                "contains Sesame. Made from fresh milk", "Contains : barley, oats|eggs"]), 0)])
    if rnd.random() < 0.5:
        bc = ean()
        sp = rnd.random()
        txt = bc if sp < 0.4 else (bc[0] + " " + bc[1:7] + " " + bc[7:]) if sp < 0.7 else (bc[:7] + "|" + bc[7:])
        if rnd.random() < 0.2:
            txt = "7" + txt
        L.row([(txt, 0)])
    if rnd.random() < 0.3:
        L.row([("FSSAI Lic. No. 10012345000123", 0)])
    if rnd.random() < 0.2:
        L.row([("Energy（kcal）：" + num_text() + "，Protein：" + num_text() + "g", 0)])
    items = L.items
    if rnd.random() < 0.15:
        items.append({"box": box(10, 10, 0, 0, 0), "text": "   ", "score": 0.4})
    if rnd.random() < 0.1:
        items.append({"box": [[1, 2], [3, 4]], "text": "bad box"})
    if rnd.random() < 0.1:
        items.append({"text": "no box"})
    if rnd.random() < 0.1:
        items.append({"box": [[0, 0], [10, 0], [10, 10], [0, 10]], "text": 1234567, "score": "x"})
    if rnd.random() < 0.1:
        items.append({"box": [["5", 6], [10, "0"], [10, 10.5], [True, 10]], "text": ["a", 1], "score": None})
    rnd.shuffle(items)
    return items


def repair_case():
    """A lost decimal point: energy 10x the macros (the one flagged repair)."""
    L = Layout()
    P, C, F = rnd.randint(1, 9), rnd.randint(1, 30), rnd.randint(0, 9)
    E = round((4 * P + 4 * C + 9 * F) * rnd.uniform(0.97, 1.03), 1)
    for lab, v in [("Energy", str(E * 10 if rnd.random() < 0.8 else E)), ("Protein", str(P)),
                   ("Carbohydrate", str(C)), ("Total Fat", str(F))]:
        L.row([(lab, 20), (v + " g", 0)])
    return L.items


synthetic = []
for i in range(360):
    items = make_case()
    synthetic.append({"items": items, "parse": LP.parse(items)})
for i in range(40):
    items = repair_case()
    synthetic.append({"items": items, "parse": LP.parse(items)})

synth_merges = []
for i in range(0, 200, 2):
    a, b = synthetic[i]["parse"], synthetic[i + 1]["parse"]
    per = {"nutrition": dict(a, seconds=1.5, size=[100, 200]), "ingredients": dict(b, seconds=None, size=None)}
    if i % 6 == 0:   # same nutrition values in both, some disagreeing
        per["ingredients"]["nutrition"] = dict(per["nutrition"]["nutrition"])
        for k in list(per["ingredients"]["nutrition"])[:2]:
            per["ingredients"]["nutrition"][k] = per["ingredients"]["nutrition"][k] + 1.0
    per[["nutrition", "ingredients"][i % 4 // 2]]["checks"] = LP.self_checks(per["nutrition"]["nutrition"])
    m = LP.merge(per)
    bc = ean() if i % 3 else "8906144570510"
    stored = {k: (None if rnd.random() < 0.3 else round(rnd.uniform(0, 50), rnd.choice([0, 1, 2])))
              for k in LP.DB_TO_LABEL}
    synth_merges.append({"per": per, "merge": m, "barcode": bc,
                         "barcode_check": LP.barcode_check(bc, m["printed_barcodes"]),
                         "stored": stored, "compare": LP.compare(stored, m["nutrition"])})

# ------------------------------------------------------------------ helpers
fmt = []
for x in [0.0, 1.0, 40.8, 408.0, 0.5, 1e-5, 0.0001, 123456.0, 1234567.0, 1234565.0, 12.345678, 0.1 + 0.2, 999.999,
          2.5, 0.25, 0.35, 0.05, 0.15, 1.45, 100.05, 3.0000001, 1e16, 7.0 / 3, 0.125, 0.375, 2.675, 1.0005]:
    fmt.append({"x": x, "g": f"{x:g}", "f1": f"{x:.1f}", "r4": round(x, 4), "r2": round(x, 2)})
for _ in range(300):
    x = round(rnd.uniform(0, 1000), rnd.choice([0, 1, 2, 3])) * rnd.choice([1, 1, 4, 9, 0.1])
    fmt.append({"x": x, "g": f"{x:g}", "f1": f"{x:.1f}", "r4": round(x, 4), "r2": round(x, 2)})
for _ in range(200):
    x = rnd.randint(0, 40000) * 2.5 / 1000
    fmt.append({"x": x, "g": f"{x:g}", "f1": f"{x:.1f}", "r4": round(x, 4), "r2": round(x, 2)})

barcodes = []
for _ in range(150):
    b = ean()
    barcodes.append({"code": b, "ok": LP.gs1_ok(b), "eq": LP.gs1_equivalent(b)})
lines_cases = [["8 906144 570510"], ["89061445|705107"], ["Lic no 10012345000123"], ["034340570480"],
               ["0 34340 57048 0"], ["call 1800 123 4567"], ["ab 8906144570510"], ["8906144570510 x y"]]
for _ in range(100):
    lines_cases.append([ean() + rnd.choice(["", " ", "|", "7"]) + ("" if rnd.random() < 0.6 else ean()[:3])])
printed = [{"lines": ls, "out": LP.printed_barcodes(ls)} for ls in lines_cases]
splits = [{"s": s, "out": LP.split_top(s)} for s in [
    "Water, Sugar (Cane, Beet), Salt & Pepper.", "a [b, c], d", "x & y & z", ", , ;", "Milk (3.5% fat), Cocoa ((x, y), z)"]]

golden = {"parser_version": LP.PARSER_VERSION, "real": real, "merges": merges, "synthetic": synthetic,
          "synthetic_merges": synth_merges, "fmt": fmt, "barcodes": barcodes, "printed": printed, "splits": splits}
OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text(json.dumps(golden, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
print("real", len(real), "merges", len(merges), "synthetic", len(synthetic), "bytes", OUT.stat().st_size)
