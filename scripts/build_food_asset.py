"""Build the phone's food reference assets from the master JSON in docs/food/.

  docs/food/ingredients_natural.json  ->  app/assets/food/ingredients.json
  docs/food/dishes_to_define.json     ->  app/assets/food/dishes_to_define.json

Output is UTF-8 without BOM, stable (source order, sorted keys inside items, 1-space indent), with
top-level version/generated/count. Standard library only; paths are relative to this repo.
Usage: python scripts/build_food_asset.py [--src DIR] [--out DIR] [--generated YYYY-MM-DD]"""
import argparse
import hashlib
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCHEMA_VERSION = 1

ING_FIELDS = ("id", "name_en", "name_te_draft", "te_transliteration", "aliases", "group",
              "native_or_introduced", "availability", "scientific_name", "ifct_code", "ifct_name",
              "ifct_match", "ifct_url", "confidence")
DISH_FIELDS = ("id", "name_en", "name_te", "te_transliteration", "status", "description",
               "key_ingredient_ids", "notes")

# A Telugu name the owner has not settled: the note says so, or the item is tagged [UNCERTAIN].
_TE_UNSURE = re.compile(r"\[UNCERTAIN\]|telugu[^|.;]{0,60}\b(uncertain|unsure)\b", re.I)


def origin_of(text) -> str:
    t = (text or "").strip().lower()
    if t.startswith("native"):
        return "native"
    if t.startswith("introduced"):
        return "introduced"
    if t.startswith("unsure"):
        return "unsure"
    return "na"  # minerals, animals, water: the origin question does not apply


def is_uncertain(item: dict) -> bool:
    """True when the Telugu name should be checked first: flagged in notes, missing, or a draft/unsure
    record whose notes question the Telugu name."""
    te = (item.get("name_te_draft") or "").strip()
    notes = item.get("notes") or ""
    if not te:
        return True
    if _TE_UNSURE.search(notes):
        return True
    return item.get("confidence") in ("unsure", "draft") and bool(re.search(r"telugu", notes, re.I)) and \
        bool(re.search(r"uncertain|unsure|verify", notes, re.I))


def asset_item(it: dict) -> dict:
    out = {k: it.get(k) for k in ING_FIELDS}
    out["aliases"] = [a for a in (it.get("aliases") or []) if isinstance(a, str) and a.strip()]
    out["origin"] = origin_of(it.get("native_or_introduced"))
    out["uncertain"] = bool(is_uncertain(it))
    return dict(sorted(out.items()))


def dish_item(it: dict) -> dict:
    out = {k: it.get(k) for k in DISH_FIELDS}
    out["key_ingredient_ids"] = list(it.get("key_ingredient_ids") or [])
    return dict(sorted(out.items()))


def _doc(items: list, generated: str) -> dict:
    digest = hashlib.sha256(json.dumps(items, ensure_ascii=False, sort_keys=True).encode("utf-8")).hexdigest()
    return {"version": SCHEMA_VERSION, "generated": generated, "content_sha256": digest[:16],
            "count": len(items), "items": items}


def write_json(path: Path, doc) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes((json.dumps(doc, ensure_ascii=False, indent=1) + "\n").encode("utf-8"))


def build(src_dir: Path, out_dir: Path, generated: str = None) -> dict:
    generated = generated or datetime.now(timezone.utc).strftime("%Y-%m-%d")
    ings = json.loads((src_dir / "ingredients_natural.json").read_text(encoding="utf-8-sig"))
    dishes = json.loads((src_dir / "dishes_to_define.json").read_text(encoding="utf-8-sig"))
    ids = [i["id"] for i in ings]
    if len(ids) != len(set(ids)):
        raise SystemExit("duplicate ingredient ids in the source")
    a_items = [asset_item(i) for i in ings]
    d_items = [dish_item(d) for d in dishes]
    write_json(out_dir / "ingredients.json", _doc(a_items, generated))
    write_json(out_dir / "dishes_to_define.json", _doc(d_items, generated))
    return {"ingredients": len(a_items), "uncertain": sum(i["uncertain"] for i in a_items),
            "dishes": len(d_items),
            "origin": {k: sum(1 for i in a_items if i["origin"] == k) for k in ("native", "introduced", "unsure", "na")},
            "no_telugu": sum(1 for i in a_items if not i["name_te_draft"])}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=str(ROOT / "docs" / "food"))
    ap.add_argument("--out", default=str(ROOT / "app" / "assets" / "food"))
    ap.add_argument("--generated", default=None)
    a = ap.parse_args(argv)
    r = build(Path(a.src), Path(a.out), a.generated)
    print(json.dumps(r))
    return 0


if __name__ == "__main__":
    sys.exit(main())
