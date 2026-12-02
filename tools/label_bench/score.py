"""Score every raw/<engine>__<variant>__<photo>.json against truth.json.

Metrics per photo
  raw_num : fraction of printed nutrition numbers (truth 'nutrition_printed') that appear as an exact token
            in the OCR text (pure character accuracy, no association)
  pipe    : fraction of nutrition fields whose PARSED value equals truth (number + correct row)
  wrong   : parsed fields with a value that is present but wrong (worse than missing)
  ing_raw : ingredient word recall in the whole OCR text (bag of words)
  ing_pipe: ingredient word accuracy of the PARSED list (order-aware matched words / truth words)
  checks  : self-check results on the parsed values
Writes results.json and results.md.
"""
import difflib
import glob
import json
import os
import re
import sys

from parse_label import parse

HERE = os.path.dirname(os.path.abspath(__file__))
truth = json.load(open(os.path.join(HERE, "truth.json"), encoding="utf-8"))["products"]


def words(s):
    s = s.lower().replace("（", "(").replace("）", ")")
    return re.findall(r"[a-z]+|\d+[a-z]?", s)


def num_tokens(text):
    t = text.replace(",", ".")
    return set(re.findall(r"\d+(?:\.\d+)?", t))


def seq_acc(truth_w, got_w):
    if not truth_w:
        return 1.0
    sm = difflib.SequenceMatcher(a=truth_w, b=got_w, autojunk=False)
    return sum(b.size for b in sm.get_matching_blocks()) / len(truth_w)


def score_file(path):
    d = json.load(open(path, encoding="utf-8"))
    photo = d["photo"]
    bc = photo.split("_")[0]
    tr = truth[bc]
    full = " ".join(i["text"] for i in d["items"])
    toks = num_tokens(full)
    printed = tr["nutrition_printed"]
    raw_hits = sum(1 for v in printed.values() if v in toks)
    p = parse(d["items"])
    nut = p["nutrition"]
    per_field = {}
    ok = wrong = 0
    for k, v in tr["nutrition"].items():
        got = nut.get(k)
        if got is None:
            per_field[k] = "missing"
        elif abs(got - v) < 1e-6:
            per_field[k] = "ok"
            ok += 1
        else:
            per_field[k] = f"WRONG {got}"
            wrong += 1
    extra = [k for k in nut if k not in tr["nutrition"]]
    any_fail = any(c[1] is False for c in p["checks"])
    wrong_flagged = wrong if any_fail else 0
    tw = words(tr["ingredients_text"])
    ing_raw = sum(1 for w in set(tw) if w in set(words(full))) / len(set(tw))
    got_w = words(" ".join(p["ingredients"]))
    ing_pipe = seq_acc(tw, got_w)
    extra_w = max(0, len(got_w) - int(round(ing_pipe * len(tw))))
    n_items_ok = sum(1 for x in p["ingredients"] if x.lower().strip() in tr["ingredients"])
    return {
        "photo": photo, "engine": d["engine"], "variant": d["variant"], "seconds": d["seconds"],
        "n_fields": len(tr["nutrition"]), "raw_num": raw_hits / len(printed), "pipe": ok / len(tr["nutrition"]),
        "ok": ok, "wrong": wrong, "wrong_flagged": wrong_flagged, "per_field": per_field, "extra_fields": extra,
        "ing_raw": round(ing_raw, 3), "ing_pipe": round(ing_pipe, 3), "ing_extra_words": extra_w,
        "ing_items_exact": f"{n_items_ok}/{len(tr['ingredients'])}",
        "additives": p["additives"], "allergens": p["allergens"],
        "checks": p["checks"], "repairs": p["repairs"], "parsed": nut, "ingredients": p["ingredients"],
    }


def main():
    rows = []
    for f in sorted(glob.glob(os.path.join(HERE, "raw", "*__*__*.json"))):
        if f.endswith("__timing.json") or "dryrun" in f:
            continue
        rows.append(score_file(f))
    json.dump(rows, open(os.path.join(HERE, "results.json"), "w", encoding="utf-8"), indent=1, ensure_ascii=False)
    # aggregate per engine/variant
    agg = {}
    for r in rows:
        k = (r["engine"], r["variant"])
        a = agg.setdefault(k, {"n": 0, "fields": 0, "raw": 0, "ok": 0, "wrong": 0, "ing_raw": 0, "ing_pipe": 0, "sec": 0})
        a["n"] += 1
        a["fields"] += r["n_fields"]
        a["raw"] += r["raw_num"] * r["n_fields"]
        a["ok"] += r["ok"]
        a["wrong"] += r["wrong"]
        a["wflag"] = a.get("wflag", 0) + r["wrong_flagged"]
        a["ing_raw"] += r["ing_raw"]
        a["ing_pipe"] += r["ing_pipe"]
        a["sec"] += r["seconds"]
    timings = {}
    for f in glob.glob(os.path.join(HERE, "raw", "*__timing.json")):
        t = json.load(open(f))
        timings[(t["engine"], t["variant"])] = t
    out = ["| engine | variant | photos | raw numbers found | parsed fields correct | parsed WRONG | ingr. words (raw) | ingr. words (parsed) | s/photo | peak MB |",
           "|---|---|---|---|---|---|---|---|---|---|"]
    for (e, v), a in sorted(agg.items()):
        t = timings.get((e, v), {})
        out.append(f"| {e} | {v} | {a['n']} | {a['raw'] / a['fields']:.0%} | {a['ok']}/{a['fields']} ({a['ok'] / a['fields']:.0%}) | "
                   f"{a['wrong']} ({a.get('wflag', 0)} flagged) | {a['ing_raw'] / a['n']:.0%} | {a['ing_pipe'] / a['n']:.0%} | {a['sec'] / a['n']:.1f} | {t.get('peak_mb', '?')} |")
    out.append("")
    out.append("| engine | variant | photo | raw nums | parsed ok | wrong | ingr raw | ingr parsed | items exact | s | checks |")
    out.append("|---|---|---|---|---|---|---|---|---|---|---|")
    for r in rows:
        ch = ",".join(f"{c[0]}={'ok' if c[1] else ('?' if c[1] is None else 'FAIL')}" for c in r["checks"])
        out.append(f"| {r['engine']} | {r['variant']} | {r['photo']} | {r['raw_num']:.0%} | {r['ok']}/{r['n_fields']} | {r['wrong']} | "
                   f"{r['ing_raw']:.0%} | {r['ing_pipe']:.0%} | {r['ing_items_exact']} | {r['seconds']} | {ch} |")
    open(os.path.join(HERE, "results.md"), "w", encoding="utf-8").write("\n".join(out) + "\n")
    print("\n".join(out[: 2 + len(agg)]))
    if len(sys.argv) > 1:
        for r in rows:
            if all(x in (r["engine"] + r["variant"] + r["photo"]) for x in sys.argv[1:]):
                print(json.dumps({k: r[k] for k in ("photo", "per_field", "ingredients", "additives", "allergens", "checks", "repairs")}, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
