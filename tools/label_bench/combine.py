"""Per product: merge the parsed values of the 2 label photos (both show the table).
Rule: agree -> take; one missing -> take the other; disagree -> take the photo whose self-checks all pass,
else leave EMPTY (flagged for the user). Then re-run the self-checks on the merged values.
usage: python combine.py [engine] [variant]   (default rapid_v6s raw)"""
import json
import os
import sys

from parse_label import self_checks

HERE = os.path.dirname(os.path.abspath(__file__))
eng = sys.argv[1] if len(sys.argv) > 1 else "rapid_v6s"
var = sys.argv[2] if len(sys.argv) > 2 else "raw"
truth = json.load(open(os.path.join(HERE, "truth.json"), encoding="utf-8"))["products"]
rows = [r for r in json.load(open(os.path.join(HERE, "results.json"), encoding="utf-8"))
        if r["engine"] == eng and r["variant"] == var]
tot_ok = tot = tot_wrong = 0
for bc, tr in truth.items():
    rs = [r for r in rows if r["photo"].startswith(bc)]
    if len(rs) != 2:
        continue
    passes = [all(c[1] is not False for c in r["checks"]) for r in rs]
    merged, conflicts = {}, []
    for k in tr["nutrition"]:
        vals = [r["parsed"].get(k) for r in rs]
        if vals[0] is not None and vals[1] is not None and abs(vals[0] - vals[1]) > 1e-6:
            good = [v for v, ps in zip(vals, passes) if ps]
            if len(good) == 1:
                merged[k] = good[0]
            else:
                conflicts.append(k)
        elif vals[0] is not None or vals[1] is not None:
            merged[k] = vals[0] if vals[0] is not None else vals[1]
    ok = sum(1 for k, v in tr["nutrition"].items() if merged.get(k) is not None and abs(merged[k] - v) < 1e-6)
    wrong = sum(1 for k, v in tr["nutrition"].items() if merged.get(k) is not None and abs(merged[k] - v) >= 1e-6)
    chk = self_checks(merged)
    tot_ok += ok; tot += len(tr["nutrition"]); tot_wrong += wrong
    print(f"{bc}: {ok}/{len(tr['nutrition'])} correct, {wrong} wrong, conflicts left empty: {conflicts}, "
          f"checks: {[(c[0], c[1]) for c in chk]}")
print(f"{eng} {var} best-of-two-photos: {tot_ok}/{tot} correct ({tot_ok / tot:.0%}), {tot_wrong} wrong")
