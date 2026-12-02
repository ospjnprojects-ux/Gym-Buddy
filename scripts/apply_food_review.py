"""Turn the owner's in-app name checks into data changes. NEVER applies silently.

  python scripts/apply_food_review.py                      dry run: reads the answers from the running server
                                                           (GET /admin/food/review, loopback + admin token),
                                                           writes docs/food/review_changes.md, changes nothing else
  python scripts/apply_food_review.py --from file.json     read an export made by `gymbuddy review --export file.json`
  python scripts/apply_food_review.py --apply              also update docs/food/ingredients_natural.json,
                                                           regenerate app/assets/food/*.json and FOOD_NAMES_REVIEW.md
Options: --docs DIR  --asset-dir DIR  (defaults: repo docs/food, app/assets/food), --port N, --data-dir DIR.

Rules (field name_te only; each user's latest answer per item counts once):
  wrong > correct, with a suggestion that clearly leads  -> name_te_draft = suggestion, confidence verified-by-owner.
      One 'wrong' + suggestion from the single owner is enough. A suggestion may be 'Telugu | transliteration'.
  correct > wrong and correct > unsure                    -> confidence verified-by-owner.
  notes ('also called ...')                               -> added to aliases when short; long notes are only listed.
  ties, correct vs wrong, two different suggestions, wrong without suggestion -> CONFLICT: listed, not applied.
  unsure only, and field 'fact' answers                   -> listed, not applied."""
import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_food_asset as B  # noqa: E402

VERIFIED = "verified-by-owner"
_ALSO = re.compile(r"^\s*(also\s+called|also\s+known\s+as|aka)\s*[:\-]?\s*", re.I)


# ------------------------------------------------------------------ decision logic (pure)
def split_suggestion(text: str):
    """'తెలుగు | translit' -> (te, translit or None)."""
    if "|" in text:
        te, tr = text.split("|", 1)
        return te.strip(), (tr.strip() or None)
    return text.strip(), None


def alias_candidates(notes):
    """Short 'also called X' style notes -> alias strings; (aliases, leftover long notes)."""
    ali, left = [], []
    for n in notes:
        t = _ALSO.sub("", n["text"]).strip()
        if not t:
            continue
        if len(t) <= 40:
            ali.extend(p.strip() for p in re.split(r"[,;/]", t) if p.strip())
        else:
            left.append(n["text"])
    return ali, left


def decide(item: dict, entry: dict) -> dict:
    """item = ingredient record, entry = one aggregate row for (item, name_te)."""
    c, w, u = (entry["counts"][k] for k in ("correct", "wrong", "unsure"))
    sug = entry.get("suggestions") or []
    ali, left = alias_candidates(entry.get("notes") or [])
    d = {"id": item["id"], "name_en": item.get("name_en"), "old_te": item.get("name_te_draft"),
         "counts": entry["counts"], "action": "none", "set": {}, "alias_add": [], "conflict": None,
         "info": [], "notes_left": left, "suggestions": sug}
    if w > 0:
        if not sug:
            d["conflict"] = "marked wrong but no replacement was typed"
        elif w <= c:
            d["conflict"] = f"correct ({c}) is not outvoted by wrong ({w})"
        elif len(sug) > 1 and sug[0]["count"] == sug[1]["count"]:
            d["conflict"] = "suggestions tie: " + " / ".join(f"{s['text']} x{s['count']}" for s in sug)
        else:
            te, tr = split_suggestion(sug[0]["text"])
            if not te:
                d["conflict"] = "empty suggestion"
            else:
                d["action"] = "rename"
                d["set"] = {"name_te_draft": te, "confidence": VERIFIED}
                if tr:
                    d["set"]["te_transliteration"] = tr
                else:
                    d["info"].append("transliteration unchanged; check it matches the new Telugu spelling")
                if len(sug) > 1:
                    d["info"].append("other suggestions: " + " / ".join(f"{s['text']} x{s['count']}" for s in sug[1:]))
    elif c > 0:
        if c > u:
            d["action"] = "verify"
            d["set"] = {"confidence": VERIFIED}
        else:
            d["conflict"] = f"correct ({c}) vs unsure ({u}) is not a majority"
    elif u > 0:
        d["info"].append(f"only 'not sure' answers ({u}); nothing changed")
    if d["action"] != "none":
        new_ali = [a for a in ali if a.lower() not in {x.lower() for x in item.get("aliases") or []}
                   and a.lower() != (d["set"].get("name_te_draft") or "").lower()]
        d["alias_add"] = list(dict.fromkeys(new_ali))
    elif ali:
        d["info"].append("alias notes not applied: " + ", ".join(ali))
    return d


def plan(ingredients: list, review: dict) -> dict:
    by_id = {i["id"]: i for i in ingredients}
    decisions, unknown, facts = [], [], []
    for e in review.get("items", []):
        if e["item_id"] not in by_id:
            unknown.append(e["item_id"])
        elif e["field"] == "fact":
            facts.append(e)
        elif e["field"] == "name_te":
            decisions.append(decide(by_id[e["item_id"]], e))
    return {"decisions": decisions, "unknown": sorted(set(unknown)), "facts": facts,
            "answers": review.get("answers", 0), "users": review.get("users", 0)}


def apply_plan(ingredients: list, pl: dict) -> list:
    """Returns a NEW list; only name_te_draft / te_transliteration / aliases / confidence are touched."""
    by_id = {d["id"]: d for d in pl["decisions"] if d["action"] != "none"}
    out = []
    for it in ingredients:
        d = by_id.get(it["id"])
        if d is None:
            out.append(it)
            continue
        n = dict(it)
        n.update(d["set"])
        if d["alias_add"]:
            n["aliases"] = list(it.get("aliases") or []) + d["alias_add"]
        out.append(n)
    return out


# ------------------------------------------------------------------ rendering
def render_changes(pl: dict, applied: bool) -> str:
    dec = pl["decisions"]
    changes = [d for d in dec if d["action"] != "none"]
    conflicts = [d for d in dec if d["conflict"]]
    other = [d for d in dec if d["action"] == "none" and not d["conflict"]]
    L = ["# Food review: proposed changes" + (" (APPLIED)" if applied else " (dry run, nothing changed)"), "",
         f"Answers read: {pl['answers']} from {pl['users']} user(s). Items with name checks: {len(dec)}. "
         f"Would change: {len(changes)}. Conflicts: {len(conflicts)}.", ""]
    L.append("## Changes")
    if not changes:
        L.append("- none")
    for d in changes:
        cn = d["counts"]
        agree = f"correct {cn['correct']}, wrong {cn['wrong']}, unsure {cn['unsure']}"
        if d["action"] == "rename":
            L.append(f"- **{d['id']}** ({d['name_en']}): name_te_draft `{d['old_te']}` -> `{d['set']['name_te_draft']}`"
                     + (f", transliteration -> `{d['set']['te_transliteration']}`" if "te_transliteration" in d["set"] else "")
                     + f", confidence -> {VERIFIED} [{agree}]")
        else:
            L.append(f"- **{d['id']}** ({d['name_en']}): `{d['old_te']}` confirmed, confidence -> {VERIFIED} [{agree}]")
        if d["alias_add"]:
            L.append("  - aliases += " + ", ".join(d["alias_add"]))
        for x in d["info"]:
            L.append("  - " + x)
    L += ["", "## Conflicts (not applied, decide by hand)"]
    if not conflicts:
        L.append("- none")
    for d in conflicts:
        cn = d["counts"]
        L.append(f"- **{d['id']}** ({d['name_en']}, now `{d['old_te']}`): {d['conflict']} "
                 f"[correct {cn['correct']}, wrong {cn['wrong']}, unsure {cn['unsure']}]")
    L += ["", "## Other (nothing to change)"]
    if not other:
        L.append("- none")
    for d in other:
        L.append(f"- **{d['id']}**: " + "; ".join(d["info"] or ["no verdict"]))
    long_notes = [(d["id"], n) for d in dec for n in d["notes_left"]]
    if long_notes:
        L += ["", "## Long notes (read by hand)"]
        L += [f"- **{i}**: {n}" for i, n in long_notes]
    if pl["facts"]:
        L += ["", "## Fact doubts (never applied automatically)"]
        for e in pl["facts"]:
            cn = e["counts"]
            L.append(f"- **{e['item_id']}**: correct {cn['correct']}, wrong {cn['wrong']}, unsure {cn['unsure']}"
                     + "".join(f"; note: {n['text']}" for n in e.get("notes", [])))
    if pl["unknown"]:
        L += ["", "## Unknown item ids (ignored)", "- " + ", ".join(pl["unknown"])]
    return "\n".join(L) + "\n"


def render_names_review(ingredients: list, old_md: str) -> str:
    """Rebuild FOOD_NAMES_REVIEW.md: header and 'Sources used' kept verbatim, item lines regenerated."""
    lines = old_md.split("\n")
    first = next((i for i, l in enumerate(lines) if l.startswith("## ")), len(lines))
    src = next((i for i, l in enumerate(lines) if l.startswith("## Sources used")), len(lines))
    head, tail = lines[:first], lines[src:]
    groups: dict = {}
    for it in ingredients:
        groups.setdefault(it["group"], []).append(it)
    body = []
    for g, items in groups.items():
        body.append(f"## {g}")
        for it in items:
            te = it.get("name_te_draft") or "?"
            tr = it.get("te_transliteration") or "?"
            flags = []
            if B.is_uncertain(it):
                flags.append("[UNCERTAIN]")
            if it.get("confidence") == VERIFIED:
                flags.append("[VERIFIED BY OWNER]")
            flags.append("[IFCT " + (f"{it['ifct_code']} " if it.get("ifct_code") else "") + f"{it.get('ifct_match')}]")
            body.append(f"- {it['name_en']} / {te} / {tr} / {', '.join(it.get('aliases') or [])} " + " ".join(flags))
        body.append("")
    return "\n".join(head + body + tail)


# ------------------------------------------------------------------ io
def fetch_review(port: int, data_dir: Path) -> dict:
    try:
        tok = (data_dir / "admin_token").read_text(encoding="utf-8").strip()
    except OSError:
        raise SystemExit(f"admin token not found in {data_dir}; start the server once or use --from file.json")
    req = urllib.request.Request(f"http://127.0.0.1:{port}/admin/food/review?field=name_te",
                                 headers={"X-Admin-Token": tok})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())
    except (urllib.error.URLError, OSError) as e:
        raise SystemExit(f"cannot reach the server on port {port} ({e}); use --from file.json")


def write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode("utf-8"))


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="src")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--docs", default=str(ROOT / "docs" / "food"))
    ap.add_argument("--asset-dir", default=str(ROOT / "app" / "assets" / "food"))
    ap.add_argument("--port", type=int, default=int(os.environ.get("GYMBUDDY_PORT", "8000")))
    ap.add_argument("--data-dir", default=os.environ.get("GYMBUDDY_DATA", str(ROOT / "server" / "data")))
    a = ap.parse_args(argv)
    docs = Path(a.docs)
    ings = json.loads((docs / "ingredients_natural.json").read_text(encoding="utf-8-sig"))
    review = (json.loads(Path(a.src).read_text(encoding="utf-8-sig")) if a.src
              else fetch_review(a.port, Path(a.data_dir)))
    pl = plan(ings, review)
    write_text(docs / "review_changes.md", render_changes(pl, a.apply))
    n = sum(1 for d in pl["decisions"] if d["action"] != "none")
    k = sum(1 for d in pl["decisions"] if d["conflict"])
    print(f"{len(pl['decisions'])} items checked, {n} changes, {k} conflicts -> {docs / 'review_changes.md'}")
    if not a.apply:
        print("Dry run: nothing changed. Re-run with --apply after reading review_changes.md.")
        return 0
    if not n:
        print("Nothing to apply.")
        return 0
    new = apply_plan(ings, pl)
    B.write_json(docs / "ingredients_natural.json", new)
    mdp = docs / "FOOD_NAMES_REVIEW.md"
    old = mdp.read_text(encoding="utf-8-sig") if mdp.exists() else ""
    write_text(mdp, render_names_review(new, old))
    print(json.dumps(B.build(docs, Path(a.asset_dir))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
