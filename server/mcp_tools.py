"""Shared helpers for the GymBuddy MCP server and the control API: paths, MCP config,
MCP call log, and the read/write query helpers behind the MCP tools.

Standard library only (imported by the CLI, the HTTP server and the MCP process)."""
import json
import os
import re
import db as _DB
import time
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

import food_rules as FR
import product_rules as PR

BASE = Path(__file__).resolve().parent
DATA = Path(os.environ.get("GYMBUDDY_DATA") or (BASE / "data"))
DB_PATH = Path(os.environ.get("GYMBUDDY_DB") or (DATA / "gymbuddy.db"))
CONFIG_PATH = DATA / "mcp_config.json"
LOG_PATH = DATA / "mcp_log.jsonl"
PRODUCTS_DIR = DATA / "products"
PRODUCT_ROLES = ("nutrition", "ingredients", "product")

READ_TOOLS = ["list_users", "list_workouts", "get_workout", "list_session_library",
              "list_sessions", "get_session", "list_routines",  # last three: DEPRECATED aliases
              "get_progress", "weekly_stats", "list_notes", "server_status", "list_gyms", "streaks",
              "list_day_marks", "list_feedback", "list_diet", "diet_summary", "body_weight",
              "search_products", "get_product", "list_machines", "list_exercise_library", "vault_stats",
              "search_ingredients", "get_ingredient", "label_status", "problem_reports"]
WRITE_TOOLS = ["add_note", "create_routine", "add_food", "set_product_analysis",
               "set_ingredient_nutrients"]
ALL_TOOLS = READ_TOOLS + WRITE_TOOLS


class McpError(Exception):
    """Error whose message is safe to show to the LLM."""


# ------------------------------------------------------------------- config
def default_config() -> dict:
    return {"enabled": True, "writes_enabled": False,
            "tools": {t: (t in READ_TOOLS) for t in ALL_TOOLS}}


def read_config() -> dict:
    """Current config merged over defaults (missing/corrupt file -> defaults). Read on every call."""
    cfg = default_config()
    try:
        raw = json.loads(CONFIG_PATH.read_text(encoding="utf-8-sig"))
        if isinstance(raw, dict):
            for k in ("enabled", "writes_enabled"):
                if isinstance(raw.get(k), bool):
                    cfg[k] = raw[k]
            if isinstance(raw.get("tools"), dict):
                for t, v in raw["tools"].items():
                    if t in cfg["tools"] and isinstance(v, bool):
                        cfg["tools"][t] = v
    except Exception:
        pass
    return cfg


def update_config(patch: dict) -> dict:
    """Validate + merge a partial config and persist it atomically. Raises ValueError on bad input."""
    cfg = read_config()
    for k in ("enabled", "writes_enabled"):
        if k in patch:
            if not isinstance(patch[k], bool):
                raise ValueError(f"{k} must be a boolean")
            cfg[k] = patch[k]
    if "tools" in patch:
        if not isinstance(patch["tools"], dict):
            raise ValueError("tools must be an object")
        for t, v in patch["tools"].items():
            if t not in cfg["tools"]:
                raise ValueError(f"unknown tool: {t}")
            if not isinstance(v, bool):
                raise ValueError(f"tool toggle for {t} must be a boolean")
            cfg["tools"][t] = v
    DATA.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG_PATH.with_name(CONFIG_PATH.name + ".tmp")
    tmp.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    os.replace(tmp, CONFIG_PATH)
    return cfg


# ---------------------------------------------------------------------- log
def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def summarize_args(args: dict, limit: int = 160) -> str:
    """Compact args for the log; long strings are cut, secret-looking keys are masked."""
    out = {}
    for k, v in (args or {}).items():
        if re.search(r"pass|token|secret", k, re.I):
            out[k] = "***"
        elif isinstance(v, str) and len(v) > 40:
            out[k] = v[:40] + "..."
        elif isinstance(v, (list, dict)):
            out[k] = f"<{type(v).__name__} len={len(v)}>"
        else:
            out[k] = v
    s = json.dumps(out, ensure_ascii=False, default=str)
    return s if len(s) <= limit else s[:limit] + "..."


def log_call(tool: str, args: dict, ok: bool, ms: int) -> None:
    try:
        DATA.mkdir(parents=True, exist_ok=True)
        rec = {"time": _now_iso(), "tool": tool, "args_summary": summarize_args(args),
               "ok": ok, "ms": ms}
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    except Exception:
        pass  # logging must never break a tool call


def read_log(n: int = 100) -> List[dict]:
    """Most recent n MCP calls, newest last."""
    try:
        with open(LOG_PATH, "r", encoding="utf-8") as f:
            lines = f.readlines()[-max(1, n):]
    except OSError:
        return []
    out = []
    for ln in lines:
        try:
            out.append(json.loads(ln))
        except ValueError:
            pass
    return out


# ----------------------------------------------------------------- database
def connect(write: bool = False) -> "_DB.Connection":
    if not DB_PATH.is_file():
        raise McpError("GymBuddy database not found; start the GymBuddy server once to create it.")
    return _DB.connect(DB_PATH, read_only=not write, timeout=5, busy_timeout_ms=5000)


def _user(c, username: str) -> _DB.Row:
    try:
        r = c.execute("SELECT id, username, disabled FROM users WHERE username=?",
                      ((username or "").strip().lower(),)).fetchone()
    except _DB.OperationalError:
        r = c.execute("SELECT id, username, 0 AS disabled FROM users WHERE username=?",
                      ((username or "").strip().lower(),)).fetchone()
    if r is None:
        raise McpError(f"No such user: {username!r}. Use list_users to see usernames.")
    return r


def _exs(raw: Optional[str]) -> list:
    try:
        v = json.loads(raw or "[]")
        return v if isinstance(v, list) else []
    except ValueError:
        return []


def _num(x) -> float:
    try:
        return float(x or 0)
    except (TypeError, ValueError):
        return 0.0


MAX_SETS = 50


def _w(x) -> Optional[float]:
    """Weight coercion: finite, non-negative number or None."""
    if x is None or isinstance(x, bool):
        return None
    try:
        v = float(x)
    except (TypeError, ValueError):
        return None
    return v if v == v and v not in (float("inf"), float("-inf")) and v >= 0 else None


def _reps(x) -> int:
    if isinstance(x, bool):
        return 0
    try:
        return max(0, int(float(x or 0)))
    except (TypeError, ValueError, OverflowError):
        return 0


def _fin(x) -> Optional[float]:
    """Any finite number (may be negative) or None; bools and junk -> None."""
    if x is None or isinstance(x, bool):
        return None
    try:
        v = float(x)
    except (TypeError, ValueError):
        return None
    return v if v == v and v not in (float("inf"), float("-inf")) else None


def _bool(x) -> bool:
    if isinstance(x, str):
        return x.strip().lower() in ("1", "true", "yes")
    return bool(x) if isinstance(x, (bool, int, float)) else False


def _k(r, key, default=None):
    """Row value tolerant of DBs that predate a column."""
    return r[key] if key in r.keys() else default


def is_cardio(e) -> bool:
    """type 'cardio' wins; explicit 'strength' wins; otherwise old rows derive from category == 'cardio'."""
    if not isinstance(e, dict):
        return False
    t = e.get("type")
    if t in ("timed", "yoga"):
        return False
    if t in ("strength", "cardio"):
        return t == "cardio"
    return e.get("category") == "cardio"


def is_timed(e) -> bool:
    """Legacy v0.6 hold exercise (type 'timed'); read as a yoga pose."""
    return isinstance(e, dict) and e.get("type") == "timed"


def is_yoga(e) -> bool:
    return isinstance(e, dict) and e.get("type") == "yoga"


def is_hold(e) -> bool:
    """Yoga pose/flow or legacy timed: held-time exercises (never have a set_list)."""
    return is_yoga(e) or is_timed(e)


def clean_timed(raw) -> dict:
    """Lenient timed block: sets [{target_s int>=0, actual_s int|None}] (max 50, bad entries dropped)."""
    sets = []
    raw_sets = raw.get("sets") if isinstance(raw, dict) else None
    if isinstance(raw_sets, list):
        for s in raw_sets:
            if not isinstance(s, dict):
                continue
            t, a = _w(s.get("target_s")), _w(s.get("actual_s"))
            sets.append({"target_s": 0 if t is None else min(int(t), 86400),
                         "actual_s": None if a is None else min(int(a), 86400)})
            if len(sets) >= MAX_SETS:
                break
    return {"sets": sets}


def timed_stats(e: dict) -> dict:
    sets = clean_timed(e.get("timed") if isinstance(e, dict) else None)["sets"]
    held = [s["actual_s"] for s in sets if s["actual_s"] is not None]
    return {"sets": len(sets), "total_target_s": sum(s["target_s"] for s in sets),
            "total_held_s": sum(held), "best_hold_s": max(held, default=None)}


MAX_FLOW_POSES = 100
SIDES = ("none", "left_right")
HEX_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}$")
ICON_RE = re.compile(r"^[a-z0-9_]{1,40}$")
MARK_KINDS = ("rest", "sick", "travel", "missed", "overslept", "busy", "other")
MARK_REASON_MAX = 200
MARK_NOTE_MAX = 2000
DESC_MAX = 5000
EX_DESC_MAX = 2000


def clean_description(x, limit: int = DESC_MAX) -> str:
    return _s(x, limit)


def clean_color(x) -> Optional[str]:
    """'#RRGGBB' kept as given; anything else is dropped (None)."""
    return x if isinstance(x, str) and HEX_COLOR_RE.match(x) else None


def clean_icon(x) -> Optional[str]:
    """Icon key: 1-40 chars of [a-z0-9_]; anything else is dropped (None)."""
    return x if isinstance(x, str) and ICON_RE.match(x) else None


def valid_date(x) -> bool:
    if not isinstance(x, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", x):
        return False
    try:
        datetime.strptime(x, "%Y-%m-%d")
        return True
    except ValueError:
        return False


def clean_mark_kind(x) -> str:
    k = x.strip().lower() if isinstance(x, str) else ""
    return k if k in MARK_KINDS else "other"


# ------------------------------------------------- v0.8 machines / exercise library
LOC_KINDS = ("gym", "home", "other")
MACHINE_KINDS = ("cardio", "body_machine", "free_weights", "none")
WEIGHT_TYPES = ("stack", "plate_loaded", "free")
EXDEF_TYPES = ("strength", "cardio")
MUSCLE_RE = re.compile(r"^[a-z_]{1,40}$")
MUSCLE_KEYS = ("chest_upper", "chest_mid", "chest_lower", "lats", "traps", "rhomboids", "lower_back",
               "delts_front", "delts_side", "delts_rear", "rotator_cuff", "biceps", "triceps", "forearms",
               "abs", "obliques", "quads", "hamstrings", "glutes", "adductors", "abductors", "hip_flexors",
               "calves", "neck", "full_body", "cardio")
MAX_MUSCLES = 40
MAX_KG = 10000.0


def clean_loc_kind(x) -> str:
    k = x.strip().lower() if isinstance(x, str) else ""
    return k if k in LOC_KINDS else "gym"


def _id_or_none(x) -> Optional[str]:
    if isinstance(x, str):
        return x[:100] or None
    return None if x is None or isinstance(x, (bool, dict, list)) else (str(x)[:100] or None)


def clean_muscles(x) -> list:
    """Lowercase [a-z_] keys, deduped in order; bad entries dropped; unknown (but well-formed) keys kept."""
    out = []
    for m in x if isinstance(x, list) else []:
        k = m.strip().lower() if isinstance(m, str) else ""
        if MUSCLE_RE.match(k) and k not in out:
            out.append(k)
        if len(out) >= MAX_MUSCLES:
            break
    return out


def _pos(x, hi=MAX_KG) -> Optional[float]:
    v = _fin(x)
    return v if v is not None and 0 < v <= hi else None


def _nonneg(x, hi=MAX_KG) -> Optional[float]:
    v = _fin(x)
    return v if v is not None and 0 <= v <= hi else None


def clean_weight_rules(raw) -> dict:
    raw = raw if isinstance(raw, dict) else {}
    out = dict(raw)  # unknown inner keys preserved
    step = _pos(raw.get("step_kg"))
    mn, mx = _nonneg(raw.get("min_kg")), _nonneg(raw.get("max_kg"))
    if mn is not None and mx is not None and mn > mx:
        mn = mx = None
    cust = raw.get("custom_kg")
    if isinstance(cust, list):
        vals = [v for v in (_nonneg(x) for x in cust[:500]) if v is not None]
        cust = vals or None
    else:
        cust = None
    out.update(step_kg=step if step is not None else 1.0, min_kg=mn, max_kg=mx,
               type=raw.get("type") if raw.get("type") in WEIGHT_TYPES else "stack", custom_kg=cust)
    return out


def clean_cardio_rules(raw) -> Optional[dict]:
    if not isinstance(raw, dict):
        return None
    out = dict(raw)
    for k in ("speed_step", "incline_step"):
        v = _pos(raw.get(k), 100)
        out[k] = v if v is not None else 0.5
    return out


_MACHINE_KNOWN = {"id", "name", "kind", "location_id", "description", "muscles", "icon", "weight", "cardio",
                  "settings_note", "updated_at", "deleted"}
_EXDEF_KNOWN = {"id", "name", "type", "machine_id", "muscles", "description", "aliases", "updated_at", "deleted"}


def _extra_json(item, known) -> str:
    ex = {k: v for k, v in (getattr(item, "model_extra", None) or {}).items()
          if k not in known and k not in ("user_id", "device_id", "server_modified")}
    return json.dumps(ex, default=str)


def clean_machine(m) -> dict:
    """DB column values for a Machine (pydantic model with extra=allow); lenient, never raises."""
    return dict(
        name=_s(m.name, 200).strip(), kind=m.kind if m.kind in MACHINE_KINDS else "none",
        location_id=_id_or_none(m.location_id), description=_s(m.description, DESC_MAX),
        muscles=json.dumps(clean_muscles(m.muscles)), icon=clean_icon(m.icon),
        weight=json.dumps(clean_weight_rules(m.weight)),
        cardio=json.dumps(clean_cardio_rules(m.cardio)) if isinstance(m.cardio, dict) else None,
        settings_note=_s(m.settings_note, 2000), extra=_extra_json(m, _MACHINE_KNOWN))


def clean_exercise_def(d) -> dict:
    al = []
    for a in d.aliases if isinstance(d.aliases, list) else []:
        if isinstance(a, str) and a.strip() and a.strip()[:100] not in al:
            al.append(a.strip()[:100])
        if len(al) >= 30:
            break
    return dict(
        name=_s(d.name, 200).strip(), type=d.type if d.type in EXDEF_TYPES else "strength",
        machine_id=_id_or_none(d.machine_id), muscles=json.dumps(clean_muscles(d.muscles)),
        description=_s(d.description, EX_DESC_MAX), aliases=json.dumps(al),
        extra=_extra_json(d, _EXDEF_KNOWN))



def _secs(x) -> Optional[int]:
    v = _w(x)
    return None if v is None else min(int(v), 86400)


YOGA_LANGS = ("sa", "te", "en")
MAX_YOGA_POSES = 100
YOGA_NAME_MAX = 200
YOGA_DEFAULT_HOLD = 30
YOGA_DEFAULT_TRANSITION = 5
KINDS = ("gym", "yoga")


def _int_clamp(x, lo, hi, default):
    """Finite number -> int clamped to [lo, hi]; anything else -> default."""
    if x is None or isinstance(x, bool):
        return default
    try:
        v = float(x)
    except (TypeError, ValueError):
        return default
    if v != v or v in (float("inf"), float("-inf")):
        return default
    return max(lo, min(int(v), hi))


def clean_kind(x) -> str:
    return x if x in KINDS else "gym"


def _clean_names(raw, fallback: str = "") -> dict:
    """names map {sa, te, en}: each script cleaned to a stripped string (<=200); a bare string is English."""
    if isinstance(raw, str):
        raw = {"en": raw}
    raw = raw if isinstance(raw, dict) else {}
    out = {k: _s(raw.get(k), YOGA_NAME_MAX).strip() for k in YOGA_LANGS}
    if not any(out.values()) and fallback:
        out["en"] = _s(fallback, YOGA_NAME_MAX).strip()
    return out


def _clean_pose(p, fallback_name: str = "") -> Optional[dict]:
    """Lenient pose. Accepts new poses and 0.7.0 flow poses ({name, target_s, actual_s}); unknown keys kept."""
    if not isinstance(p, dict):
        return None
    out = {k: v for k, v in p.items() if k not in ("name", "target_s", "actual_s")}
    key = p.get("key")
    out["key"] = key.strip()[:100] or None if isinstance(key, str) else None
    names = p.get("names")
    if names is None and isinstance(p.get("name"), str):
        names = {"en": p.get("name")}
    out["names"] = _clean_names(names, fallback_name)
    hold = p.get("hold_s") if p.get("hold_s") is not None else p.get("target_s")
    out["hold_s"] = _int_clamp(hold, 1, 86400, YOGA_DEFAULT_HOLD)
    out["description"] = _s(p.get("description"), EX_DESC_MAX)
    return out


def _clean_results(raw, sets: int, npos: int):
    """results[set][pose] = seconds held (int) or None. Not a list -> None; rows beyond sets dropped,
    each row cut/padded to the pose count; junk cells -> None; all-empty/absent -> None."""
    if not isinstance(raw, list):
        return None
    rows = []
    for row in raw[:sets]:
        cells = row if isinstance(row, list) else []
        rows.append([_int_clamp(c, 0, 86400, None) for c in cells[:npos]] + [None] * max(0, npos - len(cells)))
    return rows or None


def _legacy_block(raw: dict, name: str) -> dict:
    """0.7.0 yoga shapes -> block. pose: sets [{target_s, actual_s}]; flow: rounds, rounds_done, poses."""
    if raw.get("kind") == "flow" or (raw.get("kind") != "pose" and isinstance(raw.get("poses"), list)):
        poses = [q for q in (_clean_pose(p) for p in (raw.get("poses") or [])[:MAX_YOGA_POSES]
                             if isinstance(p, dict)) if q]
        actual = [_int_clamp(p.get("actual_s"), 0, 86400, None) for p in (raw.get("poses") or [])[:MAX_YOGA_POSES]
                  if isinstance(p, dict)]
        sets = _int_clamp(raw.get("rounds"), 1, 1000, 1)
        results = None
        if any(a is not None for a in actual):
            done = _int_clamp(raw.get("rounds_done"), 0, 1000, 0) or 1
            results = [list(actual) for _ in range(min(done, sets))]
        return {"poses": poses, "sets": sets, "transition_s": YOGA_DEFAULT_TRANSITION, "results": results}
    raw_sets = [s for s in raw.get("sets", []) if isinstance(s, dict)] if isinstance(raw.get("sets"), list) else []
    first = _int_clamp(raw_sets[0].get("target_s"), 1, 86400, YOGA_DEFAULT_HOLD) if raw_sets else YOGA_DEFAULT_HOLD
    if not raw_sets:
        return {"poses": [], "sets": 1, "transition_s": YOGA_DEFAULT_TRANSITION, "results": None}
    sets = min(len(raw_sets), 1000)
    acts = [_int_clamp(s.get("actual_s"), 0, 86400, None) for s in raw_sets[:sets]]
    pose = {"key": None, "names": _clean_names(None, name or "Pose"), "hold_s": first, "description": ""}
    if raw.get("sides") in SIDES and raw.get("sides") != "none":
        pose["sides"] = raw["sides"]
    return {"poses": [pose], "sets": sets, "transition_s": YOGA_DEFAULT_TRANSITION,
            "results": [[a] for a in acts] if any(a is not None for a in acts) else None}


def _is_legacy_yoga(raw: dict) -> bool:
    return (raw.get("kind") in ("pose", "flow") or isinstance(raw.get("sets"), list) or "rounds" in raw
            or "rounds_done" in raw)


def clean_yoga(raw, name: str = "", legacy_timed=None) -> dict:
    """Lenient YogaBlock {poses, sets, transition_s, results} (+ unknown keys). Legacy 0.7.0 shapes (pose with
    sets, flow with rounds) and legacy timed blocks are normalised to a block. Never raises."""
    if not isinstance(raw, dict):
        raw = {"kind": "pose", "sets": clean_timed(legacy_timed)["sets"]} if isinstance(legacy_timed, dict) else {}
    legacy = _is_legacy_yoga(raw)
    src = _legacy_block(raw, name) if legacy else raw
    poses = [q for q in (_clean_pose(p) for p in (src.get("poses") if isinstance(src.get("poses"), list) else [])[:MAX_YOGA_POSES]) if q]
    for i, q in enumerate(poses):
        if not any(q["names"].values()):
            q["names"]["en"] = f"Pose {i + 1}"
    sets = _int_clamp(src.get("sets"), 1, 1000, 1)
    out = {k: v for k, v in src.items() if k not in ("kind", "sides", "rounds", "rounds_done")} if not legacy else {}
    out.update(poses=poses, sets=sets, transition_s=_int_clamp(src.get("transition_s"), 0, 3600, YOGA_DEFAULT_TRANSITION),
               results=_clean_results(src.get("results"), sets, len(poses)))
    return out


def yoga_stats(e: dict) -> dict:
    """Totals for a yoga item or a legacy timed exercise (read as a one-pose block)."""
    if is_yoga(e):
        y = clean_yoga(e.get("yoga"), str(e.get("name") or ""), e.get("timed"))
    else:
        y = clean_yoga(None, "", e.get("timed") if isinstance(e, dict) else None)
    return block_stats(y)


def block_stats(y: dict) -> dict:
    """poses_done = hold results recorded, total_held_s = their sum, sets_done = sets with any result."""
    res = y.get("results") or []
    cells = [c for row in res for c in row if c is not None]
    return {"sets": y["sets"], "poses": len(y["poses"]), "sets_done": sum(1 for r in res if any(c is not None for c in r)),
            "poses_done": len(cells), "total_target_s": sum(p["hold_s"] for p in y["poses"]) * y["sets"],
            "total_held_s": sum(cells), "best_hold_s": max(cells, default=None)}


def session_yoga(kind, raw):
    """Top-level session/workout yoga block: only for kind 'yoga' (empty block when missing)."""
    return clean_yoga(raw) if clean_kind(kind) == "yoga" else None


def apply_kind_yoga(d: dict) -> dict:
    """In place: kind default gym; yoga block cleaned for yoga sessions and removed for gym ones."""
    d["kind"] = clean_kind(d.get("kind"))
    if d["kind"] == "yoga":
        d["yoga"] = clean_yoga(d.get("yoga"))
    else:
        d.pop("yoga", None)
    return d


def item_count(e) -> int:
    """Items an exercise contributes to a workout/session: a yoga block counts its poses, anything else 1."""
    if is_yoga(e):
        return len(clean_yoga(e.get("yoga"), "", e.get("timed"))["poses"])
    return 1


def clean_cardio(raw, name: str = "") -> dict:
    """Lenient cardio block: activity str, incline/speed/distance non-negative numbers or None, duration_s int or None."""
    raw = raw if isinstance(raw, dict) else {}
    act = raw.get("activity")
    act = act.strip() if isinstance(act, str) else ("" if act is None else str(act))
    dur = _w(raw.get("duration_s"))
    return {"activity": act or name or "",
            "incline": _w(raw.get("incline")), "speed_kmh": _w(raw.get("speed_kmh")),
            "distance_km": _w(raw.get("distance_km")),
            "duration_s": None if dur is None else int(dur)}


def cardio_stats(e: dict) -> dict:
    """distance/duration/speed/pace for a cardio exercise; any two of speed/distance/time give the third."""
    c = clean_cardio(e.get("cardio") if isinstance(e, dict) else None, (e or {}).get("name", ""))
    dist, dur, spd = c["distance_km"], c["duration_s"], c["speed_kmh"]
    if dist is None and spd and dur:
        dist = spd * dur / 3600
    if spd is None and dist and dur:
        spd = dist / (dur / 3600)
    pace = (dur / 60) / dist if dist and dur else None  # minutes per km
    r = lambda v, n: None if v is None else round(v, n)
    return {"activity": c["activity"], "incline": c["incline"], "distance_km": r(dist, 3),
            "duration_s": dur, "avg_speed_kmh": r(spd, 2), "pace_min_per_km": r(pace, 2)}


def set_list_of(e: dict) -> List[dict]:
    """Per-set list of an exercise: valid set_list entries (bad ones dropped, max 50), else derived by
    expanding reps x sets at weight_kg (identical sets). Cardio exercises have no sets."""
    if is_cardio(e) or is_hold(e):
        return []
    raw = e.get("set_list") if isinstance(e, dict) else None
    out: List[dict] = []
    if isinstance(raw, list):
        for s in raw:
            if isinstance(s, dict):
                item = {"reps": _reps(s.get("reps")), "weight_kg": _w(s.get("weight_kg"))}
                # v0.12 (ADDENDUM W): when the set was finished and which values the user set by hand
                if isinstance(s.get("done_at"), str) and 0 < len(s["done_at"]) <= 40:
                    item["done_at"] = s["done_at"]
                for flag in ("reps_manual", "weight_manual"):
                    if s.get(flag) is True:
                        item[flag] = True
                out.append(item)
            if len(out) >= MAX_SETS:
                break
    if out or not isinstance(e, dict):
        return out
    n = min(MAX_SETS, _reps(e.get("sets")))
    return [{"reps": _reps(e.get("reps")), "weight_kg": _w(e.get("weight_kg"))} for _ in range(n)]


def with_summary(e: dict) -> dict:
    """Core cleaning plus the v0.8 equipment links (def_id, machine_id, muscles) when present."""
    out = _with_summary_core(e)
    if isinstance(e, dict):
        for k in ("def_id", "machine_id"):
            if k in e:
                out[k] = _id_or_none(e.get(k))
        if "muscles" in e:
            out["muscles"] = clean_muscles(e.get("muscles"))
    return out


def _with_summary_core(e: dict) -> dict:
    """Copy of exercise (unknown keys kept) with type/done defaulted. Strength: set_list normalised and
    sets/reps/weight_kg recomputed from it. Cardio: no set_list (never a fake one), cardio block cleaned."""
    out = dict(e)
    out["done"] = _bool(e.get("done"))
    out["description"] = clean_description(e.get("description"), EX_DESC_MAX)
    if is_cardio(e):
        out["type"] = "cardio"
        out.pop("set_list", None)
        out["cardio"] = clean_cardio(e.get("cardio"), str(e.get("name") or ""))
        out.pop("timed", None)
        out.pop("yoga", None)
        out["sets"], out["reps"] = _reps(e.get("sets")), _reps(e.get("reps"))
        out["weight_kg"] = None
        return out
    if is_yoga(e):
        out.pop("set_list", None)  # never invent a set_list for yoga
        out.pop("cardio", None)
        out.pop("timed", None)
        out["yoga"] = clean_yoga(e.get("yoga"), str(e.get("name") or ""), e.get("timed"))
        out.update(sets=out["yoga"]["sets"], reps=0, weight_kg=None)
        return out
    if is_timed(e):  # legacy: kept as written (type 'timed'), treated as a yoga pose by every statistic
        out.pop("set_list", None)
        out.pop("cardio", None)
        out.pop("yoga", None)
        out["timed"] = clean_timed(e.get("timed"))
        out.update(sets=len(out["timed"]["sets"]), reps=0, weight_kg=None)
        return out
    out["type"] = "strength"
    out.pop("cardio", None)
    out.pop("timed", None)
    out.pop("yoga", None)
    sl = set_list_of(e)
    out["set_list"] = sl
    if sl:
        ws = [s["weight_kg"] for s in sl if s["weight_kg"] is not None]
        out.update(sets=len(sl), reps=sl[0]["reps"], weight_kg=max(ws) if ws else None)
    return out


def normalize_exercise(raw) -> Optional[dict]:
    """Lenient write-time cleaning shared by the HTTP sync and MCP writes. Unknown keys are preserved;
    only non-dict garbage is dropped."""
    if not isinstance(raw, dict):
        return None
    out = dict(raw)
    for k in ("id", "name", "equipment"):
        v = raw.get(k)
        out[k] = v if isinstance(v, str) else ("" if v is None else str(v))
    out["category"] = raw.get("category") if raw.get("category") in ("weight_training", "bodyweight", "cardio", "other") else "other"
    out["weight_kg"] = _w(raw.get("weight_kg")) if raw.get("weight_kg") is not None else None
    for k in ("reps", "sets"):
        out[k] = _reps(raw.get(k))
    return with_summary(out)


def set_stats(e: dict) -> dict:
    """Per-set math: volume = sum(reps*weight) over weighted sets; bodyweight (no weight) sets add to
    total_reps only; best set = highest weight (ties: more reps), else most reps."""
    sl = set_list_of(e)
    weighted = [s for s in sl if s["weight_kg"] is not None]
    bw = [s for s in sl if s["weight_kg"] is None]
    best = None
    if weighted:
        best = max(weighted, key=lambda s: (s["weight_kg"], s["reps"]))
    elif bw:
        best = max(bw, key=lambda s: s["reps"])
    return {"sets": len(sl),
            "volume_kg": round(sum(s["reps"] * s["weight_kg"] for s in weighted), 1),
            "total_reps": sum(s["reps"] for s in bw),
            "top_weight_kg": max((s["weight_kg"] for s in weighted), default=None),
            "best_set": dict(best) if best else None}


def _volume(e: dict) -> float:
    return set_stats(e)["volume_kg"]


def _minutes(w) -> Optional[float]:
    try:
        a = datetime.fromisoformat(w["start_at"].replace("Z", "+00:00"))
        b = datetime.fromisoformat(w["end_at"].replace("Z", "+00:00"))
        return round((b - a).total_seconds() / 60, 1)
    except Exception:
        return None


STATUSES = ("planned", "running", "done")


def derive_status(status, start_at, end_at) -> str:
    """Stored status if valid, else derived: end_at -> done, start_at -> running, else planned."""
    if status in STATUSES:
        return status
    if end_at:
        return "done"
    return "running" if start_at else "planned"


def _status(r) -> str:
    """Effective status of a workouts row (tolerates DBs that predate the status column)."""
    keys = r.keys()
    return derive_status(r["status"] if "status" in keys else None, r["start_at"], r["end_at"])


def _clamp(v, lo, hi, default):
    try:
        return max(lo, min(hi, int(v)))
    except (TypeError, ValueError):
        return default


# --------------------------------------------------------------- read tools
def session_counts(c, uid: str) -> dict:
    """sessions = running + done (planned sessions are not counted as sessions)."""
    n = {"planned": 0, "running": 0, "done": 0}
    for r in c.execute("SELECT * FROM workouts WHERE user_id=? AND deleted=0", (uid,)):
        n[_status(r)] += 1
    return {"sessions": n["running"] + n["done"], **n}


def list_users() -> list:
    with connect() as c:
        rows = c.execute("SELECT * FROM users ORDER BY created_at").fetchall()
        out = []
        for r in rows:
            cnt = lambda t: c.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id=? AND deleted=0",
                                      (r["id"],)).fetchone()[0]
            sc = session_counts(c, r["id"])
            ks = r.keys()
            out.append({"username": r["username"], "created_at": r["created_at"],
                        "sessions": sc["sessions"], "planned": sc["planned"], "running": sc["running"],
                        "done": sc["done"], "routines": cnt("routines"), "notes": cnt("notes"),
                        "contrib_products": r["contrib_products"] if "contrib_products" in ks else 0,
                        "contrib_photos": r["contrib_photos"] if "contrib_photos" in ks else 0,
                        "last_contrib_at": r["last_contrib_at"] if "last_contrib_at" in ks else None})
    return out


def _ex_brief(e: dict, mnames: Optional[dict] = None) -> dict:
    d = _ex_brief_core(e)
    mid = _id_or_none(e.get("machine_id"))
    d.update(def_id=_id_or_none(e.get("def_id")), machine_id=mid, muscles=clean_muscles(e.get("muscles")),
             machine=(mnames or {}).get(mid) if mid else None)
    return d


def _machine_names(c, uid) -> dict:
    try:
        return {r["id"]: r["name"] for r in c.execute("SELECT id, name FROM machines WHERE user_id=?", (uid,))}
    except _DB.OperationalError:
        return {}


def _ex_brief_core(e: dict) -> dict:
    desc = clean_description(e.get("description"), EX_DESC_MAX)
    if is_yoga(e):
        y = clean_yoga(e.get("yoga"), str(e.get("name") or ""), e.get("timed"))
        return {"name": e.get("name", ""), "type": "yoga", "done": _bool(e.get("done")),
                "description": desc, "yoga": y, **{k: v for k, v in yoga_stats(e).items() if k != "kind"}}
    if is_timed(e):
        return {"name": e.get("name", ""), "type": "timed", "done": _bool(e.get("done")), "description": desc,
                "timed": clean_timed(e.get("timed")), **timed_stats(e)}
    if is_cardio(e):
        return {"name": e.get("name", ""), "type": "cardio", "done": _bool(e.get("done")), "description": desc,
                **cardio_stats(e)}
    st = set_stats(e)
    return {"name": e.get("name", ""), "type": "strength", "done": _bool(e.get("done")), "description": desc,
            "set_list": set_list_of(e), "volume_kg": st["volume_kg"],
            "total_reps": st["total_reps"], "top_weight_kg": st["top_weight_kg"]}


def checkin_brief(r) -> Optional[dict]:
    """Check-in text/weight and media COUNTS only (raw media is never exposed through MCP)."""
    try:
        extra = json.loads(_k(r, "extra") or "{}")
    except ValueError:
        return None
    ci = clean_checkin(extra.get("checkin")) if isinstance(extra, dict) and "checkin" in extra else None
    if not ci:
        return None
    return {"body_weight_kg": ci["body_weight_kg"], "note": ci["note"], "at": ci["at"],
            "photo_count": len(ci["photos"]), "voice_count": len(ci["voice"]),
            "video_count": len(ci["videos"])}


def _row_extra(r) -> dict:
    try:
        xtra = json.loads(_k(r, "extra") or "{}")
    except ValueError:
        xtra = {}
    return xtra if isinstance(xtra, dict) else {}


def _row_yoga(r):
    """(kind, top-level YogaBlock or None) of a session/workout row (stored in its extra JSON)."""
    xtra = _row_extra(r)
    kind = clean_kind(xtra.get("kind"))
    return kind, session_yoga(kind, xtra.get("yoga"))


def _wk_fields(r, exs: list) -> dict:
    """New v0.5 session fields + done-tick and cardio totals."""
    dicts = [e for e in exs if isinstance(e, dict)]
    cs = [cardio_stats(e) for e in dicts if is_cardio(e)]
    ys = [yoga_stats(e) for e in dicts if is_hold(e)]
    kind, top = _row_yoga(r)
    if top is not None:
        ys.append(block_stats(top))
    xtra = _row_extra(r)
    return {"description": _k(r, "description") or "", "color": _k(r, "color"), "icon": _k(r, "icon"),
            "session_id": xtra.get("session_id") or _k(r, "routine_id"),
            "kind": kind, "yoga": top,
            "item_count": sum(item_count(e) for e in dicts) + (len(top["poses"]) if top else 0),
            "yoga_hold_s": sum(y["total_held_s"] for y in ys),
            "yoga_poses_done": sum(y["poses_done"] for y in ys),
            "yoga_sets_done": sum(y["sets_done"] for y in ys),
            "yoga_sets": sum(y["sets"] for y in ys),
            "yoga_best_hold_s": max((y["best_hold_s"] for y in ys if y["best_hold_s"] is not None), default=None),
            "checkin": checkin_brief(r), "estimated_min": _k(r, "estimated_min"), "gym_id": _k(r, "gym_id"), "gym_name": _k(r, "gym_name"),
            "gym_lat": _k(r, "gym_lat"), "gym_lon": _k(r, "gym_lon"),
            "at_gym": bool(_k(r, "at_gym", 0)), "manual": bool(_k(r, "manual", 0)),
            "exercises_done": sum(1 for e in dicts if _bool(e.get("done"))),
            "total_distance_km": round(sum(c["distance_km"] or 0 for c in cs), 3),
            "cardio_minutes": round(sum(c["duration_s"] or 0 for c in cs) / 60, 1)}


def list_workouts(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
                  limit: int = 20) -> list:
    """WORKOUTS = performed/planned instances on a date (wire key 'workouts'); older name: list_sessions."""
    limit = _clamp(limit, 1, 200, 20)
    with connect() as c:
        u = _user(c, username)
        q, p = "SELECT * FROM workouts WHERE user_id=? AND deleted=0", [u["id"]]
        if date_from:
            q += " AND date>=?"
            p.append(date_from)
        if date_to:
            q += " AND date<=?"
            p.append(date_to)
        rows = c.execute(q + " ORDER BY COALESCE(NULLIF(start_at,''), date, updated_at) DESC "
                        "LIMIT ?", p + [limit]).fetchall()
        mnames = _machine_names(c, u["id"])
    out = []
    for r in rows:
        exs = [e for e in _exs(r["exercises"]) if isinstance(e, dict)]
        out.append({"id": r["id"], "name": r["name"], "status": _status(r), "date": r["date"], "day": r["day"],
                    "start_at": r["start_at"], "end_at": r["end_at"], "minutes": _minutes(r),
                    "exercise_count": len(exs), "routine_id": r["routine_id"],
                    "total_volume_kg": round(sum(_volume(e) for e in exs), 1),
                    **_wk_fields(r, exs), "exercises": [_ex_brief(e, mnames) for e in exs]})
    return out


def list_sessions(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
                  limit: int = 20) -> list:
    """DEPRECATED alias of list_workouts."""
    return list_workouts(username, date_from, date_to, limit)


def get_session(username: str, session_id: str) -> dict:
    """DEPRECATED alias of get_workout."""
    return get_workout(username, session_id)


def get_workout(username: str, workout_id: str) -> dict:
    session_id = workout_id
    with connect() as c:
        u = _user(c, username)
        r = c.execute("SELECT * FROM workouts WHERE user_id=? AND id=? AND deleted=0",
                      (u["id"], session_id)).fetchone()
        mnames = _machine_names(c, u["id"])
    if r is None:
        raise McpError(f"No workout {session_id!r} for user {username!r}. Use list_workouts to find ids.")
    raw = [e for e in _exs(r["exercises"]) if isinstance(e, dict)]
    ex = []
    for e in raw:
        d = with_summary(e)
        d.setdefault("machine_id", None)
        d.setdefault("muscles", [])
        d["machine"] = mnames.get(d["machine_id"]) if d["machine_id"] else None
        if is_hold(e):
            d.update({k: v for k, v in yoga_stats(e).items() if k != "kind"})
            if is_timed(e):
                d.update(timed_stats(e))
            d.update(volume_kg=0.0, total_reps=0)
        elif is_cardio(e):
            d.update(cardio_stats(e))
            d.update(volume_kg=0.0, total_reps=0)
        else:
            d.update({k: v for k, v in set_stats(e).items() if k != "sets"})
        ex.append(d)
    st = _status(r)
    return {"id": r["id"], "name": r["name"], "status": st, "date": r["date"], "day": r["day"],
            "start_at": r["start_at"], "end_at": r["end_at"], "minutes": _minutes(r),
            "routine_id": r["routine_id"], **_wk_fields(r, raw), "exercises": ex,
            "total_volume_kg": 0.0 if st == "planned" else round(sum(e["volume_kg"] for e in ex), 1),
            "total_reps": 0 if st == "planned" else sum(e["total_reps"] for e in ex),
            "counts_toward_stats": st != "planned"}


def _est(x) -> Optional[int]:
    v = _fin(x)
    return None if v is None or v < 0 or v > 100000 else int(v)


def list_session_library(username: str) -> list:
    """SESSIONS = the user's reusable plans (wire key 'routines'); older name: list_routines."""
    with connect() as c:
        u = _user(c, username)
        rows = c.execute("SELECT * FROM routines WHERE user_id=? AND deleted=0 ORDER BY name",
                         (u["id"],)).fetchall()
    out = []
    for r in rows:
        xtra = _row_extra(r)
        kind, top = _row_yoga(r)
        exs = [with_summary(e) for e in _exs(r["exercises"]) if isinstance(e, dict)]
        ys = [yoga_stats(e) for e in exs if is_hold(e)] + ([block_stats(top)] if top else [])
        out.append({"kind": kind, "yoga": top, "yoga_poses": sum(y["poses"] for y in ys),
                    "yoga_sets": sum(y["sets"] for y in ys), "yoga_total_target_s": sum(y["total_target_s"] for y in ys),
                    "id": r["id"], "name": r["name"], "description": _k(r, "description") or "",
                    "color": _k(r, "color"), "icon": _k(r, "icon"), "estimated_min": _est(xtra.get("estimated_min")),
                    "item_count": sum(item_count(e) for e in exs) + (len(top["poses"]) if top else 0),
                    "exercises": exs, "updated_at": r["updated_at"]})
    return out


def list_routines(username: str) -> list:
    """DEPRECATED alias of list_session_library."""
    return list_session_library(username)


def list_gyms(username: str) -> list:
    with connect() as c:
        u = _user(c, username)
        try:
            rows = c.execute("SELECT * FROM gyms WHERE user_id=? AND deleted=0 ORDER BY name",
                             (u["id"],)).fetchall()
        except _DB.OperationalError:  # DB from before gyms existed
            return []
    return [{"id": r["id"], "name": r["name"], "kind": clean_loc_kind(_k(r, "kind")), "lat": r["lat"],
             "lon": r["lon"], "radius_m": r["radius_m"], "updated_at": r["updated_at"]} for r in rows]


def _jl(raw, default):
    try:
        return json.loads(raw) if raw else default
    except ValueError:
        return default


def list_machines(username: str, location_id: Optional[str] = None, kind: Optional[str] = None) -> list:
    """The user's equipment (machines, cardio machines, free weights) with weight rules and muscles."""
    if kind is not None and kind not in MACHINE_KINDS:
        raise McpError("kind must be one of: " + ", ".join(MACHINE_KINDS))
    with connect() as c:
        u = _user(c, username)
        try:
            rows = c.execute("SELECT * FROM machines WHERE user_id=? AND deleted=0 ORDER BY name",
                             (u["id"],)).fetchall()
            locs = {r["id"]: r["name"] for r in c.execute("SELECT id, name FROM gyms WHERE user_id=?", (u["id"],))}
        except _DB.OperationalError:
            return []
    out = []
    for r in rows:
        if location_id and r["location_id"] != location_id:
            continue
        if kind and r["kind"] != kind:
            continue
        out.append({"id": r["id"], "name": r["name"], "kind": r["kind"], "location_id": r["location_id"],
                    "location": locs.get(r["location_id"]), "description": r["description"],
                    "muscles": _jl(r["muscles"], []), "icon": r["icon"], "weight": _jl(r["weight"], {}),
                    "cardio": _jl(r["cardio"], None), "settings_note": r["settings_note"],
                    "updated_at": r["updated_at"]})
    return out


def vault_stats(username: Optional[str] = None) -> list:
    """Encrypted-backup totals per user: item count, ciphertext bytes, media bytes, last upload time, devices.
    NUMBERS ONLY. The server holds no key and this tool never selects a blob, an item id or a media id."""
    with connect() as c:
        if username:
            users = [_user(c, username)]
        else:
            users = c.execute("SELECT * FROM users ORDER BY created_at").fetchall()
        out = []
        for u in users:
            try:
                n, b = c.execute("SELECT COUNT(*), COALESCE(SUM(size),0) FROM vault_items WHERE user_id=?",
                                 (u["id"],)).fetchone()
                mb, mf = c.execute("SELECT COALESCE(SUM(bytes),0), COUNT(*) FROM vault_media WHERE user_id=?",
                                   (u["id"],)).fetchone()
                meta = c.execute("SELECT last_seq, last_upload_at FROM vault_meta WHERE user_id=?",
                                 (u["id"],)).fetchone()
                dev = c.execute("SELECT COUNT(*) FROM devices WHERE user_id=? AND revoked_at IS NULL",
                                (u["id"],)).fetchone()[0]
            except _DB.OperationalError:  # database from before 0.13.0
                n = b = mb = mf = dev = 0
                meta = None
            out.append({"username": u["username"], "items": n, "bytes": b, "media_files": mf, "media_bytes": mb,
                        "last_seq": meta["last_seq"] if meta else 0,
                        "last_upload_at": meta["last_upload_at"] if meta else None, "devices": dev,
                        "encrypted": True})
    return out


def list_exercise_library(username: str, query: Optional[str] = None, muscle: Optional[str] = None,
                          limit: int = 100) -> list:
    """The user's own exercise definitions (library entries), optionally filtered by a text query (name,
    aliases, machine name) and a muscle key."""
    limit = _clamp(limit, 1, 500, 100)
    q = (query or "").strip().lower()
    mu = (muscle or "").strip().lower()
    with connect() as c:
        u = _user(c, username)
        try:
            rows = c.execute("SELECT * FROM exercise_defs WHERE user_id=? AND deleted=0 ORDER BY name",
                             (u["id"],)).fetchall()
        except _DB.OperationalError:
            return []
        mnames = _machine_names(c, u["id"])
    out = []
    for r in rows:
        muscles, aliases = _jl(r["muscles"], []), _jl(r["aliases"], [])
        mname = mnames.get(r["machine_id"]) if r["machine_id"] else None
        if mu and mu not in muscles:
            continue
        if q and not any(q in str(t).lower() for t in [r["name"], mname or "", *aliases]):
            continue
        out.append({"id": r["id"], "name": r["name"], "type": r["type"], "machine_id": r["machine_id"],
                    "machine": mname, "muscles": muscles, "description": r["description"],
                    "aliases": aliases, "updated_at": r["updated_at"]})
        if len(out) >= limit:
            break
    return out


def _day(r):
    d = (r["date"] or (r["start_at"] or "")[:10] or "")[:10]
    try:
        return datetime.strptime(d, "%Y-%m-%d").date()
    except ValueError:
        return None


EXCUSED_DEFAULT = ("sick", "travel")  # v0.7.3: rest is no longer excused; it has its own budget


def compute_streaks(days, today, marks: Optional[dict] = None, excused: Optional[set] = None,
                    break_after: int = 3, max_rest_row: int = 2, rest_per_month: int = 6,
                    weekly_rest: Optional[int] = 7) -> dict:
    """ADDENDUM M streak semantics. days: set of dates with a qualifying workout; marks: {date: kind}.
    An OFF day is a day without a qualifying workout. Walking forward from the first workout (or mark):
    - excused kinds (default sick, travel): free freeze, do not count toward break_after, no budget;
    - a 'rest' mark, or an unmarked weekly_rest weekday (ISO 1=Mon..7=Sun, None = off): a valid rest day
      when fewer than max_rest_row rests came directly before it AND the calendar month's rest budget
      (rest_per_month, reset only on the 1st) is not used up; otherwise it is treated as missed;
    - any other mark and every unmarked day: missed.
    Rest and missed days count as off days in a row; when they reach break_after the streak resets to 0
    (the next workout starts a new streak). A workout resets the off-day count. Today is still open: it is
    judged only when it carries a mark. Returns current/best streak (workout days in the chain),
    last_active_date and rest_used_this_month (valid rests in today's calendar month)."""
    marks = marks or {}
    excused = set(EXCUSED_DEFAULT) if excused is None else set(excused)
    out = {"current_streak": 0, "best_streak": 0, "last_active_date": max(days).isoformat() if days else None,
           "rest_used_this_month": 0}
    if not days:
        return out
    start = min([min(days)] + ([min(marks)] if marks else []))
    cur = best = off = rest_run = 0
    used: dict = {}
    d = start
    while d <= today:
        k = marks.get(d)
        if d in days:
            cur += 1
            best = max(best, cur)
            off = rest_run = 0
        elif d == today and k is None:
            pass  # today is still open
        elif k in excused:
            pass  # freeze: neither an off day nor a rest
        else:
            is_rest = k == "rest" or (k is None and weekly_rest is not None and d.isoweekday() == weekly_rest)
            ym = (d.year, d.month)
            if is_rest and rest_run < max_rest_row and used.get(ym, 0) < rest_per_month:
                used[ym] = used.get(ym, 0) + 1
                rest_run += 1
            else:
                rest_run = 0
            off += 1
            if off >= break_after:
                cur = off = rest_run = 0
        d += timedelta(days=1)
    out.update(current_streak=cur, best_streak=best, rest_used_this_month=used.get((today.year, today.month), 0))
    return out


def _name_set(x, allowed=None) -> Optional[list]:
    if x is None:
        return None
    if isinstance(x, str):
        x = [p for p in re.split(r"[,\s]+", x) if p]
    return [str(p).strip().lower() for p in x]


_WD = {"mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7}


def _weekdays(x) -> set:
    out = set()
    for p in (_name_set(x) or []):
        if p.isdigit() and 1 <= int(p) <= 7:
            out.add(int(p))
        elif p[:3] in _WD:
            out.add(_WD[p[:3]])
        else:
            raise McpError("weekly_rest_weekday must be 1-7 (Monday=1) or weekday names like 'sun'")
    return out


def day_marks_map(c, uid: str) -> dict:
    """{date: kind} of the user's non-deleted day marks (empty on databases from before v0.7)."""
    rows = _table_rows(c, "SELECT date, kind FROM day_marks WHERE user_id=? AND deleted=0", [uid])
    out = {}
    for r in rows:
        try:
            out[datetime.strptime(r["date"], "%Y-%m-%d").date()] = r["kind"]
        except (TypeError, ValueError):
            pass
    return out


def streaks(username: str, today: Optional[str] = None, min_minutes: int = 20, gym_required: bool = True,
            break_after_off_days: int = 3, max_rest_in_a_row: int = 2, rest_per_month: int = 6,
            weekly_rest_weekday: Any = "sun", excused_kinds: Any = None) -> dict:
    min_minutes = _clamp(min_minutes, 0, 1000, 20)
    brk = _clamp(break_after_off_days, 1, 30, 3)
    mrr = _clamp(max_rest_in_a_row, 0, 30, 2)
    rpm = _clamp(rest_per_month, 0, 31, 6)
    try:
        t = datetime.strptime(today, "%Y-%m-%d").date() if today else datetime.now().date()
    except ValueError:
        raise McpError("today must be YYYY-MM-DD")
    ek = _name_set(excused_kinds)
    if ek is None:
        ek = list(EXCUSED_DEFAULT)
    bad = [k for k in ek if k not in MARK_KINDS or k == "missed"]
    if bad:
        raise McpError("excused_kinds must be from: " + ", ".join(k for k in MARK_KINDS if k != "missed"))
    wd = None
    if weekly_rest_weekday is not None and str(weekly_rest_weekday).strip().lower() not in ("", "none", "off"):
        wd = next(iter(_weekdays([weekly_rest_weekday])))
    days, total = set(), 0
    with connect() as c:
        u = _user(c, username)
        marks = day_marks_map(c, u["id"])
        for r in c.execute("SELECT * FROM workouts WHERE user_id=? AND deleted=0", (u["id"],)):
            m = _minutes(r)
            d = _day(r)
            if (_status(r) == "done" and (_k(r, "at_gym", 0) or not gym_required)
                    and m is not None and m >= min_minutes and d):
                days.add(d)
                total += 1
    wname = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"][wd - 1] if wd else None
    return {**compute_streaks(days, t, marks, set(ek), brk, mrr, rpm, wd), "rest_budget_per_month": rpm,
            "active_days": len(days), "qualifying_workouts": total, "qualifying_sessions": total,
            "rules": {"break_after_off_days": brk, "max_rest_in_a_row": mrr, "rest_per_month": rpm,
                      "weekly_rest_weekday": wname, "excused_kinds": ek, "min_minutes": min_minutes,
                      "gym_required": bool(gym_required), "day_marks_used": len(marks),
                      "counts": "done workouts lasting at least min_minutes"
                                + (" with at_gym=true" if gym_required else "")}}


def list_day_marks(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
                   kind: Optional[str] = None, limit: int = 400) -> list:
    """Day marks (rest, sick, travel, missed, overslept, busy, other) newest first; deleted ones are hidden.
    Days with neither a workout nor a mark are 'untracked' and never stored."""
    limit = _clamp(limit, 1, 2000, 400)
    if kind is not None and kind not in MARK_KINDS:
        raise McpError("kind must be one of: " + ", ".join(MARK_KINDS))
    for v in (date_from, date_to):
        if v and not valid_date(v):
            raise McpError("dates must be YYYY-MM-DD")
    with connect() as c:
        u = _user(c, username)
        q, p = "SELECT * FROM day_marks WHERE user_id=? AND deleted=0", [u["id"]]
        if date_from:
            q += " AND date>=?"
            p.append(date_from)
        if date_to:
            q += " AND date<=?"
            p.append(date_to)
        if kind:
            q += " AND kind=?"
            p.append(kind)
        rows = _table_rows(c, q + " ORDER BY date DESC LIMIT ?", p + [limit])
    return [{"date": r["date"], "kind": r["kind"], "reason": r["reason"], "note": r["note"],
             "updated_at": r["updated_at"]} for r in rows]


def _history(c, uid: str) -> Dict[str, list]:
    hist: Dict[str, list] = {}
    for r in c.execute("SELECT * FROM workouts WHERE user_id=? AND deleted=0 "
                       "ORDER BY COALESCE(NULLIF(start_at,''), date, updated_at)", (uid,)):
        if _status(r) == "planned":  # planned sessions never count toward progress
            continue
        kind, top = _row_yoga(r)
        if top is not None and r["name"]:  # a yoga session is tracked under its name
            hist.setdefault(r["name"].strip().lower(), []).append(
                (r["date"] or (r["start_at"] or "")[:10], {"name": r["name"], "type": "yoga", "yoga": top}))
        for e in _exs(r["exercises"]):
            if not isinstance(e, dict):
                continue
            name = e.get("name") or ""
            if is_cardio(e):  # cardio is tracked per activity
                name = clean_cardio(e.get("cardio"), name)["activity"] or name
            if name:
                hist.setdefault(name.strip().lower(), []).append(
                    (r["date"] or (r["start_at"] or "")[:10], e))
    return hist


def _cardio_progress(name: str, entries: list) -> dict:
    rows = [(d, cardio_stats(e)) for d, e in entries]
    dist = [c["distance_km"] for _, c in rows if c["distance_km"]]
    paces = [c["pace_min_per_km"] for _, c in rows if c["pace_min_per_km"]]
    spd = [c["avg_speed_kmh"] for _, c in rows if c["avg_speed_kmh"]]
    return {"exercise": rows[-1][1]["activity"] or name, "type": "cardio", "times_done": len(rows),
            "total_distance_km": round(sum(dist), 3),
            "total_duration_s": sum(c["duration_s"] or 0 for _, c in rows),
            "best_distance_km": max(dist, default=None), "best_pace_min_per_km": min(paces, default=None),
            "best_speed_kmh": max(spd, default=None), "last_done": rows[-1][0],
            "recent_trend": [{"date": d, **{k: c[k] for k in ("distance_km", "duration_s", "avg_speed_kmh",
                                                              "pace_min_per_km", "incline")}}
                             for d, c in rows[-8:]]}


def _timed_progress(name: str, entries: list) -> dict:
    """Yoga poses/flows and legacy timed holds: best hold and total held seconds per exercise."""
    rows = [(d, yoga_stats(e)) for d, e in entries]
    holds = [c["best_hold_s"] for _, c in rows if c["best_hold_s"] is not None]
    last = entries[-1][1]
    return {"exercise": last.get("name", name), "type": "yoga" if is_yoga(last) else "timed",
            "description": clean_description(last.get("description"), EX_DESC_MAX), "times_done": len(rows),
            "best_hold_s": max(holds, default=None), "total_held_s": sum(c["total_held_s"] for _, c in rows),
            "total_poses_done": sum(c["poses_done"] for _, c in rows),
            "total_sets_done": sum(c["sets_done"] for _, c in rows),
            "last_done": rows[-1][0],
            "recent_trend": [{"date": d, "best_hold_s": c["best_hold_s"], "total_held_s": c["total_held_s"],
                              "total_target_s": c["total_target_s"], "sets": c["sets"],
                              "sets_done": c["sets_done"], "poses_done": c["poses_done"]} for d, c in rows[-8:]]}


def _progress_for(name: str, entries: list) -> dict:
    strength = [x for x in entries if not is_cardio(x[1]) and not is_hold(x[1])]
    if not strength:
        if all(is_hold(x[1]) for x in entries):
            return _timed_progress(name, entries)
        return _cardio_progress(name, [x for x in entries if is_cardio(x[1])] or entries)
    entries = strength
    stats = [(d, e, set_stats(e)) for d, e in entries]
    sets = [st["best_set"] for _, _, st in stats if st["best_set"]]
    weighted = [x for x in sets if x["weight_kg"] is not None]
    pool = weighted or sets
    best = max(pool, key=lambda x: (x["weight_kg"] or 0, x["reps"])) if pool else None
    tops = [st["top_weight_kg"] for _, _, st in stats if st["top_weight_kg"] is not None]
    return {"exercise": entries[-1][1].get("name", name), "type": "strength",
            "description": clean_description(entries[-1][1].get("description"), EX_DESC_MAX),
            "times_done": len(entries),
            "best_weight_kg": max(tops) if tops else None,
            "best_set": best,
            "total_volume_kg": round(sum(st["volume_kg"] for _, _, st in stats), 1),
            "total_reps": sum(st["total_reps"] for _, _, st in stats),
            "last_done": entries[-1][0],
            "recent_trend": [{"date": d, "top_weight_kg": st["top_weight_kg"], "volume_kg": st["volume_kg"],
                              "total_reps": st["total_reps"], "sets": st["sets"],
                              "set_list": set_list_of(e)}
                             for d, e, st in stats[-8:]]}


def get_progress(username: str, exercise: Optional[str] = None) -> Any:
    with connect() as c:
        hist = _history(c, _user(c, username)["id"])
    if exercise:
        key = exercise.strip().lower()
        hit = hist.get(key) or next((v for k, v in hist.items() if key in k), None)
        if not hit:
            raise McpError(f"No history for exercise {exercise!r}. Call get_progress without "
                           f"'exercise' to list the exercises this user has logged.")
        return _progress_for(key, hit)
    return [{k: v for k, v in _progress_for(n, h).items() if k != "recent_trend"}
            for n, h in sorted(hist.items())]


def weekly_stats(username: str, weeks: int = 4, today: Optional[str] = None) -> list:
    weeks = _clamp(weeks, 1, 52, 4)
    today = datetime.strptime(today, "%Y-%m-%d").date() if today else datetime.now().date()  # today: tests only
    start = today - timedelta(days=today.weekday()) - timedelta(weeks=weeks - 1)
    buckets = {(start + timedelta(weeks=i)).isoformat(): {"sessions": 0, "minutes": 0.0, "volume_kg": 0.0,
                                                          "total_reps": 0, "distance_km": 0.0, "cardio_minutes": 0.0,
                                                          "yoga_hold_s": 0, "yoga_items": 0, "yoga_poses_done": 0, "yoga_sets": 0}
               for i in range(weeks)}
    with connect() as c:
        u = _user(c, username)
        rows = c.execute("SELECT * FROM workouts "
                         "WHERE user_id=? AND deleted=0 AND date>=?", (u["id"], start.isoformat())).fetchall()
    for r in rows:
        if _status(r) == "planned":  # planned sessions are excluded from statistics
            continue
        try:
            d = datetime.strptime(r["date"], "%Y-%m-%d").date()
        except (TypeError, ValueError):
            continue
        b = buckets.get((d - timedelta(days=d.weekday())).isoformat())
        if b is None:
            continue
        b["sessions"] += 1
        b["minutes"] += _minutes(r) or 0
        top = _row_yoga(r)[1]
        if top is not None:
            ts = block_stats(top)
            b["yoga_hold_s"] += ts["total_held_s"]
            b["yoga_items"] += ts["poses"]
            b["yoga_poses_done"] += ts["poses_done"]
            b["yoga_sets"] += ts["sets_done"]
        for e in _exs(r["exercises"]):
            if isinstance(e, dict):
                if is_cardio(e):
                    cs = cardio_stats(e)
                    b["distance_km"] += cs["distance_km"] or 0
                    b["cardio_minutes"] += (cs["duration_s"] or 0) / 60
                    continue
                if is_hold(e):
                    ys = yoga_stats(e)
                    b["yoga_hold_s"] += ys["total_held_s"]
                    b["yoga_items"] += item_count(e)
                    b["yoga_poses_done"] += ys["poses_done"]
                    b["yoga_sets"] += ys["sets_done"]
                    continue
                st = set_stats(e)
                b["volume_kg"] += st["volume_kg"]
                b["total_reps"] += st["total_reps"]
    return [{"week_start": k, "sessions": v["sessions"], "workouts": v["sessions"],
             "yoga_hold_s": v["yoga_hold_s"], "yoga_items": v["yoga_items"],
             "yoga_poses_done": v["yoga_poses_done"], "yoga_sets": v["yoga_sets"],
             "minutes": round(v["minutes"], 1),
             "volume_kg": round(v["volume_kg"], 1), "total_reps": v["total_reps"],
             "distance_km": round(v["distance_km"], 3), "cardio_minutes": round(v["cardio_minutes"], 1)}
            for k, v in buckets.items()]


def list_notes(username: str, limit: int = 20) -> list:
    limit = _clamp(limit, 1, 200, 20)
    with connect() as c:
        u = _user(c, username)
        rows = c.execute("SELECT id, title, body, updated_at FROM notes WHERE user_id=? AND deleted=0 "
                         "ORDER BY updated_at DESC LIMIT ?", (u["id"], limit)).fetchall()
    return [dict(r) for r in rows]


def server_status() -> dict:
    import urllib.request
    port = int(os.environ.get("GYMBUDDY_PORT", "8000"))
    http = False
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/health", timeout=0.7) as r:
            http = r.status == 200
    except Exception:
        pass
    addresses: list = []
    if http:
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/addresses", timeout=1.5) as r:
                addresses = json.loads(r.read().decode("utf-8")).get("addresses", [])
        except Exception:
            addresses = []
    with connect() as c:
        counts = {t: c.execute(f"SELECT COUNT(*) FROM {t}" + ("" if t == "users" else " WHERE deleted=0")
                               ).fetchone()[0] for t in ("users", "workouts", "routines", "notes")}
        pl = sum(1 for r in c.execute("SELECT * FROM workouts WHERE deleted=0") if _status(r) == "planned")
        counts["workouts"] -= pl  # planned sessions are not sessions yet
        counts["planned_workouts"] = pl
        for t, key in (("gyms", "gyms"), ("food", "food_entries"), ("feedback", "feedback")):
            try:
                counts[key] = c.execute(f"SELECT COUNT(*) FROM {t} WHERE deleted=0").fetchone()[0]
            except _DB.OperationalError:
                counts[key] = 0
        try:
            counts["feedback_new"] = c.execute(
                "SELECT COUNT(*) FROM feedback WHERE deleted=0 AND status='new'").fetchone()[0]
        except _DB.OperationalError:
            counts["feedback_new"] = 0
    return {"http_server_running": http, "port": port, "database": "ok", "counts": counts,
            "addresses": addresses}



# ------------------------------------------------ shared anonymous product database (read)
_NUT = ("kcal", "protein", "carbs", "fat", "sugars", "fiber", "salt", "sat_fat")


def photo_flags(barcode: str) -> dict:
    d = PRODUCTS_DIR / barcode
    return {role: any((d / f"{role}.{e}").is_file() for e in ("jpg", "png", "webp")) for role in PRODUCT_ROLES}


def _col(r, k):
    """Column value, or None when the (read-only) database predates the column."""
    return r[k] if k in r.keys() else None


def product_dict(r, photos: dict) -> dict:
    """Phone/MCP shape of a product. Never contains any contributor information."""
    return {"barcode": r["barcode"], "name": r["name"], "brand": r["brand"], "quantity": r["quantity"],
            "serving_size_g": r["serving_size_g"], "nutrients": {k: r[k + "_100g"] for k in _NUT},
            "ingredients_text": r["ingredients_text"], "source": r["source"], "photos": photos,
            "name_te": _col(r, "name_te"), "ingredients_te": _col(r, "ingredients_te"),
            "preservatives": _col(r, "preservatives_text"),
            "analysis_state": _col(r, "analysis_state") or "none", "analysis_note": _col(r, "analysis_note")}


def search_products(query: Optional[str] = None, limit: int = 20) -> list:
    """Search the shared product database by barcode, name or brand (substring, case-insensitive)."""
    limit = _clamp(limit, 1, 100, 20)
    q, a = "SELECT * FROM products", []
    s = (query or "").strip()
    if s:
        like = "%" + s.replace("!", "!!").replace("%", "!%").replace("_", "!_") + "%"
        q += " WHERE barcode LIKE ? ESCAPE '!' OR name LIKE ? ESCAPE '!' OR brand LIKE ? ESCAPE '!'"
        a = [like, like, like]
    with connect() as c:
        try:
            rows = c.execute(q + " ORDER BY updated_at DESC, barcode LIMIT ?", a + [limit]).fetchall()
        except _DB.OperationalError:
            return []
    return [product_dict(r, photo_flags(r["barcode"])) for r in rows]


def label_status(barcode: Optional[str] = None) -> dict:
    """F1.2 server label reading: queue, recent jobs, product totals and (with a barcode) that product's label.json
    (nutrition read per photo and merged, self-checks, ingredients, barcode check, cut-out state). Read from the files
    only, so it also works while the HTTP server is stopped. STATUS ONLY: queueing a job is the owner's CLI/panel."""
    import labels
    bc = None if barcode is None else str(barcode).strip()
    if bc is not None and not re.fullmatch(r"[0-9]{8,14}", bc):
        raise McpError("barcode must be 8 to 14 digits")
    try:
        out = labels.status_from_files(bc)
    except LookupError:
        raise McpError(f"No product with barcode {bc}.")
    if bc is not None and isinstance((out.get("product") or {}).get("label"), dict):
        for ph in (out["product"]["label"].get("photos") or {}).values():
            ph.pop("lines", None)   # raw OCR lines are long; the parsed fields are what matter here
    return out


def problem_reports(report_id: Optional[str] = None, include_acked: bool = False) -> dict:
    """D2-A problem reports the phones sent (crashes/errors/manual), grouped by fingerprint. Read-only, from the database
    file (works while the HTTP server is stopped). Everything was redacted by the server before it was stored."""
    import reports
    rid = None if report_id is None else str(report_id).strip().lower()
    if rid is not None and not re.fullmatch(r"[0-9a-f]{4,12}", rid):
        raise McpError("report_id is the 12-character id shown in the list")
    try:
        c = reports.open_ro()
    except FileNotFoundError:
        return {"reports": [], "unacked": 0, "total": 0, "retention_days": reports.RETENTION_DAYS}
    try:
        if rid is not None:
            d = reports.detail(c, rid) if reports.tables_ready(c) else None
            if d is None:
                raise McpError(f"No problem report group {rid}.")
            return d
        out = reports.list_view(c)
    finally:
        c.close()
    if not include_acked:
        out["reports"] = [g for g in out["reports"] if not g["acked"]]
    return out


def get_product(barcode: str) -> dict:
    bc = str(barcode or "").strip()
    if not re.fullmatch(r"[0-9]{8,14}", bc):
        raise McpError("barcode must be 8 to 14 digits")
    with connect() as c:
        try:
            r = c.execute("SELECT * FROM products WHERE barcode=?", (bc,)).fetchone()
        except _DB.OperationalError:
            r = None
    if r is None:
        raise McpError(f"No product with barcode {bc}.")
    return product_dict(r, photo_flags(bc))


def set_product_analysis(barcode: str, nutrients: Optional[dict] = None, serving_size_g: Optional[float] = None,
                         name: Optional[str] = None, name_te: Optional[str] = None,
                         ingredients_text: Optional[str] = None, ingredients_te: Optional[str] = None,
                         preservatives: Optional[str] = None, state: Optional[str] = None,
                         note: Optional[str] = None) -> dict:
    """WRITE (admin-level): fill the analysed table of a product from its photos. Only the arguments given
    are changed (they overwrite). state: none|processing|needs_photo|ready; needs_photo needs a note (the reason
    shown on the phone); ready needs nutrition values. Setting nutrients on a product that is still in
    'processing' does not change the state by itself; pass state='ready'."""
    bc = str(barcode or "").strip()
    if not PR.valid_barcode(bc):
        raise McpError("barcode must be 8 to 14 digits")
    body: dict = {}
    if nutrients is not None:
        body["nutrients"] = nutrients
    for k, v in (("serving_size_g", serving_size_g), ("name", name), ("name_te", name_te),
                 ("ingredients_text", ingredients_text), ("ingredients_te", ingredients_te),
                 ("preservatives", preservatives), ("analysis_state", state), ("analysis_note", note)):
        if v is not None:
            body[k] = v
    if not body:
        raise McpError("nothing to change: pass nutrients, ingredients_text, ingredients_te, preservatives, "
                       "name, name_te, serving_size_g, state or note")
    try:
        upd = PR.clean_product(body, partial=True, admin=True)
        with connect(write=True) as c:
            r = PR.admin_update(c, bc, upd, _now_iso(), any(photo_flags(bc).values()))
    except PR.BadInput as e:
        raise McpError(str(e))
    if r is None:
        raise McpError(f"No product with barcode {bc}.")
    return {"ok": True, "product": product_dict(r, photo_flags(bc))}



# ------------------------------------------------- ingredient reference database (0.14.0)
def search_ingredients(query: Optional[str] = None, group: Optional[str] = None,
                       confidence: Optional[str] = None, limit: int = 20) -> list:
    """Search the ingredient database by id, English or Telugu name or alias (substring, case-insensitive)."""
    if group and group not in FR.GROUPS:
        raise McpError("group must be one of: " + ", ".join(FR.GROUPS))
    if confidence and confidence not in FR.CONFIDENCE:
        raise McpError("confidence must be one of: " + ", ".join(FR.CONFIDENCE))
    limit = _clamp(limit, 1, 100, 20)
    with connect() as c:
        try:
            rows, _ = FR.search_ingredients(c, query or "", group or "", confidence or "", limit, 0)
        except _DB.OperationalError:
            return []
    return rows


def get_ingredient(ingredient_id: str) -> dict:
    rid = str(ingredient_id or "").strip().lower()
    if not FR.ID_RE.fullmatch(rid):
        raise McpError("ingredient_id must be 2-64 characters of a-z, 0-9 and _")
    with connect() as c:
        try:
            r = c.execute("SELECT * FROM ingredients WHERE id=? AND deleted=0", (rid,)).fetchone()
        except _DB.OperationalError:
            r = None
    if r is None:
        raise McpError(f"No ingredient with id {rid}. Use search_ingredients.")
    return FR.ingredient_public(r)


def set_ingredient_nutrients(ingredient_id: str, nutrients: dict, source: str, confidence: str,
                             source_ref: Optional[str] = None, name_en: Optional[str] = None,
                             name_te: Optional[str] = None, aliases: Optional[list] = None,
                             group: Optional[str] = None) -> dict:
    """WRITE: set (merge) per-100 g nutrient values of an ingredient with their source and confidence, both
    REQUIRED. A key given as null clears that nutrient (unknown). confidence 'verified' is reserved for the
    owner (admin review); an assistant uses 'draft' or 'estimated'. An unknown id is created when name_en and
    group are also given."""
    rid = str(ingredient_id or "").strip().lower()
    if not FR.ID_RE.fullmatch(rid):
        raise McpError("ingredient_id must be 2-64 characters of a-z, 0-9 and _")
    if not isinstance(nutrients, dict) or not nutrients:
        raise McpError("nutrients must be a non-empty object of nutrient key -> number (or null)")
    if not isinstance(source, str) or not source.strip():
        raise McpError("source is required (for example 'IFCT 2017 table 3, row A012')")
    if confidence not in ("draft", "estimated"):
        raise McpError("confidence must be 'draft' or 'estimated' ('verified' is set by the owner in the admin)")
    ts = _now_iso()
    try:
        with connect(write=True) as c:
            FR.ensure_tables(c)
            r = c.execute("SELECT * FROM ingredients WHERE id=? AND deleted=0", (rid,)).fetchone()
            patch = {"nutrients": nutrients, "source": source, "confidence": confidence}
            if source_ref is not None:
                patch["source_ref"] = source_ref
            if r is not None:
                names = {k: v for k, v in (("en", name_en), ("te", name_te), ("aliases", aliases)) if v is not None}
                if names:
                    patch["names"] = names
                if group is not None:
                    patch["group"] = group
                item = FR.clean_ingredient(FR.merge_ingredient(FR.ingredient_public(r), patch))
            else:
                if not name_en or not group:
                    raise McpError(f"No ingredient with id {rid}. To create it also pass name_en and group.")
                item = FR.clean_ingredient({"id": rid, "names": {"en": name_en, "te": name_te,
                                                                  "aliases": aliases or []},
                                            "group": group, "state": "raw", **patch})
            res = FR.upsert_ingredient(c, item, ts)
            out = FR.ingredient_public(c.execute("SELECT * FROM ingredients WHERE id=?", (rid,)).fetchone())
    except FR.BadInput as e:
        raise McpError(str(e))
    return {"ok": True, "result": res, "ingredient": out}


# ------------------------------------------------- v0.6 cleaning (shared by HTTP + MCP)
MEDIA_ID_RE = re.compile(r"^[0-9a-fA-F][0-9a-fA-F-]{7,63}$")  # uuid-like: hex digits and dashes only
MEDIA_KINDS = ("photo", "voice", "video")
FEEDBACK_KINDS = ("idea", "bug", "other")
FEEDBACK_STATUSES = ("new", "seen", "done")
MEALS = ("breakfast", "lunch", "dinner", "snack", "other")
_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_TIME_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


def _s(x, limit: int) -> str:
    if x is None or isinstance(x, (dict, list)):
        return ""
    return (x if isinstance(x, str) else str(x))[:limit]


def _ts(x) -> Optional[str]:
    if not isinstance(x, str) or not x.strip():
        return None
    try:
        d = datetime.fromisoformat(x.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=timezone.utc)
    return d.astimezone(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z")


def clean_media_refs(raw, kind: str) -> List[dict]:
    """Lenient MediaRef list: refs without a valid uuid-like id are dropped; kind is forced to `kind`."""
    out: List[dict] = []
    if isinstance(raw, list):
        for r in raw:
            if not isinstance(r, dict) or not isinstance(r.get("id"), str) or not MEDIA_ID_RE.match(r["id"]):
                continue
            b, d = _w(r.get("bytes")), _w(r.get("duration_s"))
            out.append({"id": r["id"].lower(), "kind": kind, "mime": _s(r.get("mime"), 100),
                        "bytes": 0 if b is None else int(b), "duration_s": None if d is None else int(d),
                        "created_at": _ts(r.get("created_at")) or _s(r.get("created_at"), 40)})
            if len(out) >= 100:
                break
    return out


def clean_checkin(raw) -> Optional[dict]:
    """Lenient check-in block; None when absent or not an object. Never loses the workout."""
    if not isinstance(raw, dict):
        return None
    wt = _fin(raw.get("body_weight_kg"))
    return {"body_weight_kg": wt if wt is not None and 0 < wt <= 700 else None,
            "note": _s(raw.get("note"), 5000),
            "photos": clean_media_refs(raw.get("photos"), "photo"),
            "voice": clean_media_refs(raw.get("voice"), "voice"),
            "videos": clean_media_refs(raw.get("videos"), "video"),
            "at": _ts(raw.get("at")) or _s(raw.get("at"), 40) or None}


def checkin_nonempty(ci: Optional[dict]) -> bool:
    return bool(ci) and bool(ci["body_weight_kg"] is not None or ci["note"].strip()
                             or ci["photos"] or ci["voice"] or ci["videos"])


def clean_food(raw: dict, fallback_date: str = "") -> dict:
    """Lenient FoodEntry fields (without id/updated_at/deleted)."""
    cal = _w(raw.get("calories"))
    date = raw.get("date") if isinstance(raw.get("date"), str) and _DATE_RE.match(raw["date"]) else None
    tm = raw.get("time") if isinstance(raw.get("time"), str) and _TIME_RE.match(raw["time"]) else ""
    bc = re.sub(r"\D", "", _s(raw.get("barcode"), 40))[:32]
    qty = _s(raw.get("quantity"), 100).strip()
    return {"date": date or fallback_date[:10], "time": tm,
            "meal": raw.get("meal") if raw.get("meal") in MEALS else "other",
            "name": _s(raw.get("name"), 200).strip(), "quantity": qty or None,
            "calories": 0.0 if cal is None else min(cal, 100000.0),
            "protein_g": _w(raw.get("protein_g")), "carbs_g": _w(raw.get("carbs_g")), "fat_g": _w(raw.get("fat_g")),
            "barcode": bc or None,
            "source": raw.get("source") if raw.get("source") in ("manual", "openfoodfacts") else "manual"}


# ---------------------------------------------------------- v0.6 read tools
def _table_rows(c, sql: str, args: list) -> list:
    try:
        return c.execute(sql, args).fetchall()
    except _DB.OperationalError:  # DB from before v0.6
        return []


def list_feedback(username: Optional[str] = None, status: Optional[str] = None, limit: int = 50) -> list:
    if status is not None and status not in FEEDBACK_STATUSES:
        raise McpError("status must be one of: new, seen, done")
    limit = _clamp(limit, 1, 200, 50)
    with connect() as c:
        q, p = ("SELECT f.*, u.username FROM feedback f JOIN users u ON u.id=f.user_id WHERE f.deleted=0"), []
        if username:
            q += " AND f.user_id=?"
            p.append(_user(c, username)["id"])
        if status:
            q += " AND f.status=?"
            p.append(status)
        rows = _table_rows(c, q + " ORDER BY f.created_at DESC LIMIT ?", p + [limit])
    out = []
    for r in rows:
        try:
            voice = json.loads(r["voice"] or "[]")
        except ValueError:
            voice = []
        out.append({"username": r["username"], "id": r["id"], "kind": r["kind"], "message": r["message"],
                    "status": r["status"], "app_version": r["app_version"], "screen": r["screen"],
                    "created_at": r["created_at"], "voice_note_count": len(voice) if isinstance(voice, list) else 0})
    return out


def _food_row(r) -> dict:
    return {"id": r["id"], "date": r["date"], "time": r["time"], "meal": r["meal"], "name": r["name"],
            "quantity": r["quantity"], "calories": r["calories"], "protein_g": r["protein_g"],
            "carbs_g": r["carbs_g"], "fat_g": r["fat_g"], "barcode": r["barcode"], "source": r["source"]}


def list_diet(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
              limit: int = 200) -> list:
    limit = _clamp(limit, 1, 1000, 200)
    with connect() as c:
        u = _user(c, username)
        q, p = "SELECT * FROM food WHERE user_id=? AND deleted=0", [u["id"]]
        if date_from:
            q += " AND date>=?"
            p.append(date_from)
        if date_to:
            q += " AND date<=?"
            p.append(date_to)
        rows = _table_rows(c, q + " ORDER BY date DESC, time DESC LIMIT ?", p + [limit])
    return [_food_row(r) for r in rows]


def diet_summary(username: str, days: int = 7) -> dict:
    days = _clamp(days, 1, 365, 7)
    start = (datetime.now().date() - timedelta(days=days - 1)).isoformat()
    with connect() as c:
        u = _user(c, username)
        rows = _table_rows(c, "SELECT * FROM food WHERE user_id=? AND deleted=0 AND date>=? ORDER BY date",
                           [u["id"], start])
    per: Dict[str, dict] = {}
    for r in rows:
        d = per.setdefault(r["date"], {"date": r["date"], "calories": 0.0, "protein_g": 0.0, "carbs_g": 0.0,
                                       "fat_g": 0.0, "entries": 0})
        d["calories"] += r["calories"] or 0
        for k in ("protein_g", "carbs_g", "fat_g"):
            d[k] += r[k] or 0
        d["entries"] += 1
    day_list = [{k: (round(v, 1) if isinstance(v, float) else v) for k, v in d.items()} for d in per.values()]
    n = len(day_list)
    avg = lambda k: round(sum(d[k] for d in day_list) / n, 1) if n else None
    return {"days_requested": days, "days_logged": n, "per_day": day_list,
            "average_per_logged_day": {"calories": avg("calories"), "protein_g": avg("protein_g"),
                                       "carbs_g": avg("carbs_g"), "fat_g": avg("fat_g")},
            "note": "macros only include entries where protein/carbs/fat were recorded"}


def body_weight(username: str, days: int = 90) -> dict:
    days = _clamp(days, 1, 3650, 90)
    start = (datetime.now().date() - timedelta(days=days - 1)).isoformat()
    pts = []
    with connect() as c:
        u = _user(c, username)
        for r in c.execute("SELECT * FROM workouts WHERE user_id=? AND deleted=0", (u["id"],)):
            ci = checkin_brief(r)
            d = _day(r)
            if ci and ci["body_weight_kg"] is not None and d and d.isoformat() >= start:
                pts.append((d, r["id"], ci["body_weight_kg"]))
    pts.sort(key=lambda x: (x[0], x[1]))
    out: dict = {"days": days, "points": [{"date": d.isoformat(), "session_id": i, "weight_kg": w} for d, i, w in pts]}
    if pts:
        ws = [w for _, _, w in pts]
        out.update(first_kg=ws[0], latest_kg=ws[-1], change_kg=round(ws[-1] - ws[0], 2),
                   min_kg=min(ws), max_kg=max(ws))
        span = (pts[-1][0] - pts[0][0]).days
        if len(pts) >= 2 and span > 0:  # least-squares slope over the dates, in kg per week
            xs = [(d - pts[0][0]).days for d, _, _ in pts]
            mx, my = sum(xs) / len(xs), sum(ws) / len(ws)
            den = sum((x - mx) ** 2 for x in xs)
            out["trend_kg_per_week"] = round(7 * sum((x - mx) * (w - my) for x, w in zip(xs, ws)) / den, 3) if den else None
        else:
            out["trend_kg_per_week"] = None
    return out


# -------------------------------------------------------------- write tools
def _clean_exercise(raw) -> dict:
    if not isinstance(raw, dict):
        raise McpError("each exercise must be an object like "
                       '{"name":"Bench Press","category":"weight_training","equipment":"Barbell",'
                       '"weight_kg":60,"reps":10,"sets":3} or a cardio one like '
                       '{"name":"Run","type":"cardio","cardio":{"activity":"Running","distance_km":5,"duration_s":1800}}')
    name = str(raw.get("name") or "").strip()
    if not name:
        raise McpError("each exercise needs a non-empty 'name'")
    src = {"id": uuid.uuid4().hex, "name": name, "category": raw.get("category"),
           "equipment": str(raw.get("equipment") or ""), "weight_kg": raw.get("weight_kg"),
           "reps": _clamp(raw.get("reps"), 0, 10000, 0), "sets": _clamp(raw.get("sets"), 0, 1000, 0),
           "set_list": raw.get("set_list"), "type": raw.get("type"), "cardio": raw.get("cardio"),
           "timed": raw.get("timed"), "yoga": raw.get("yoga"), "description": raw.get("description"),
           "done": raw.get("done")}
    if raw.get("type") == "cardio" or (raw.get("type") not in ("strength", "timed", "yoga") and raw.get("category") == "cardio"):
        src["category"] = "cardio"
    return normalize_exercise(src)


def add_note(username: str, title: str, body: str) -> dict:
    if not (title or body):
        raise McpError("provide a title or a body")
    nid, now = str(uuid.uuid4()), _now_iso()
    with connect(write=True) as c:
        u = _user(c, username)
        c.execute("INSERT INTO notes(id,user_id,title,body,updated_at,deleted,device_id,server_modified)"
                  " VALUES(?,?,?,?,?,0,'mcp',?)", (nid, u["id"], title or "", body or "", now, now))
    return {"ok": True, "id": nid, "note": "will reach the phone on its next sync"}


def create_routine(username: str, name: str, exercises: Optional[list] = None, description: Optional[str] = None,
                   color: Optional[str] = None, icon: Optional[str] = None, kind: Optional[str] = None,
                   yoga: Optional[dict] = None) -> dict:
    if not (name or "").strip():
        raise McpError("routine name is required")
    kind = clean_kind(kind)
    if kind == "yoga":
        blk = clean_yoga(yoga)
        if not blk["poses"]:
            raise McpError("a yoga session needs yoga.poses: [{names:{sa,te,en}, hold_s}] (at least one pose)")
        ex = [_clean_exercise(e) for e in (exercises or [])]
        xtra = {"kind": "yoga", "yoga": blk}
    else:
        if not isinstance(exercises, list) or not exercises:
            raise McpError("exercises must be a non-empty list")
        ex = [_clean_exercise(e) for e in exercises]
        xtra = {}
    rid, now = str(uuid.uuid4()), _now_iso()
    with connect(write=True) as c:
        u = _user(c, username)
        c.execute("INSERT INTO routines(id,user_id,name,exercises,description,color,icon,extra,updated_at,deleted,"
                  "device_id,server_modified) VALUES(?,?,?,?,?,?,?,?,?,0,'mcp',?)",
                  (rid, u["id"], name.strip(), json.dumps(ex), clean_description(description),
                   clean_color(color), clean_icon(icon), json.dumps(xtra), now, now))
    return {"ok": True, "id": rid, "exercises": len(ex), "kind": kind, "note": "will reach the phone on its next sync"}


def add_food(username: str, name: str, calories: float, date: Optional[str] = None, time: Optional[str] = None,
             meal: Optional[str] = None, quantity: Optional[str] = None, protein_g: Optional[float] = None,
             carbs_g: Optional[float] = None, fat_g: Optional[float] = None) -> dict:
    if not (name or "").strip():
        raise McpError("food name is required")
    if _w(calories) is None:
        raise McpError("calories must be a non-negative number")
    if date and not _DATE_RE.match(date):
        raise McpError("date must be YYYY-MM-DD")
    if time and not _TIME_RE.match(time):
        raise McpError("time must be HH:MM (24 h)")
    if meal and meal not in MEALS:
        raise McpError("meal must be one of: " + ", ".join(MEALS))
    now = datetime.now()
    f = clean_food({"date": date or now.strftime("%Y-%m-%d"), "time": time or now.strftime("%H:%M"),
                    "meal": meal or "other", "name": name, "quantity": quantity, "calories": calories,
                    "protein_g": protein_g, "carbs_g": carbs_g, "fat_g": fat_g, "source": "manual"})
    fid, ts = str(uuid.uuid4()), _now_iso()
    with connect(write=True) as c:
        u = _user(c, username)
        c.execute("INSERT INTO food(id,user_id,date,time,meal,name,quantity,calories,protein_g,carbs_g,fat_g,"
                  "barcode,source,updated_at,deleted,device_id,server_modified) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,'mcp',?)",
                  (fid, u["id"], f["date"], f["time"], f["meal"], f["name"], f["quantity"], f["calories"],
                   f["protein_g"], f["carbs_g"], f["fat_g"], f["barcode"], f["source"], ts, ts))
    return {"ok": True, "id": fid, "entry": f, "note": "will reach the phone on its next sync"}


# ------------------------------------------------------------------ gateway
def run_tool(name: str, fn: Callable, args: dict) -> str:
    """Config gate + logging + JSON encoding for every MCP tool call. Raises McpError on refusal."""
    t0 = time.monotonic()
    ok = False
    try:
        cfg = read_config()
        if not cfg["enabled"]:
            raise McpError("MCP is disabled in GymBuddy Server. Enable it in the server app "
                           "(MCP tab) or run `gymbuddy mcp on`.")
        if name in WRITE_TOOLS and not cfg["writes_enabled"]:
            raise McpError(f"Write tool '{name}' is blocked: write access is off in GymBuddy Server's "
                           "MCP settings. Ask the user to enable it.")
        if not cfg["tools"].get(name, False):
            raise McpError(f"Tool '{name}' is turned off in GymBuddy Server's MCP settings.")
        try:
            result = fn(**args)
        except McpError:
            raise
        except _DB.Error as e:
            raise McpError(f"database error: {e}")
        ok = True
        return json.dumps(result, ensure_ascii=False, separators=(",", ":"), default=str)
    finally:
        log_call(name, args, ok, int((time.monotonic() - t0) * 1000))
