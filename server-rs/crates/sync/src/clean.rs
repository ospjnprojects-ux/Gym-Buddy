//! 1:1 port of the lenient cleaners in `server/mcp_tools.py` (exercises, yoga, cardio, check-in, media refs, food,
//! machines, exercise library) and `server/main.py` (workout/routine/food `extra`). Never fails, never panics.
use crate::py::{self, fval, get, int_of, int_val, vget, Obj, NULL};
use gb_core::pyjson;
use serde_json::{json, Map, Value};

pub const MAX_SETS: usize = 50;
pub const DESC_MAX: usize = 5000;
pub const EX_DESC_MAX: usize = 2000;
pub const MARK_REASON_MAX: usize = 200;
pub const MARK_NOTE_MAX: usize = 2000;
pub const MARK_KINDS: [&str; 7] = [
    "rest",
    "sick",
    "travel",
    "missed",
    "overslept",
    "busy",
    "other",
];
pub const LOC_KINDS: [&str; 3] = ["gym", "home", "other"];
pub const MACHINE_KINDS: [&str; 4] = ["cardio", "body_machine", "free_weights", "none"];
pub const WEIGHT_TYPES: [&str; 3] = ["stack", "plate_loaded", "free"];
pub const EXDEF_TYPES: [&str; 2] = ["strength", "cardio"];
pub const MAX_MUSCLES: usize = 40;
pub const MAX_KG: f64 = 10000.0;
pub const MAX_YOGA_POSES: usize = 100;
pub const YOGA_NAME_MAX: usize = 200;
pub const YOGA_DEFAULT_HOLD: i64 = 30;
pub const YOGA_DEFAULT_TRANSITION: i64 = 5;
pub const FEEDBACK_KINDS: [&str; 3] = ["idea", "bug", "other"];
pub const MEALS: [&str; 5] = ["breakfast", "lunch", "dinner", "snack", "other"];
pub const STATUSES: [&str; 3] = ["planned", "running", "done"];

/// `x in ("a", "b")` for a JSON value (only an equal str matches).
pub fn is_in(x: &Value, set: &[&str]) -> bool {
    matches!(x, Value::String(s) if set.contains(&s.as_str()))
}

fn s_eq(x: &Value, s: &str) -> bool {
    matches!(x, Value::String(v) if v == s)
}

fn opt_f(v: Option<f64>) -> Value {
    v.map(fval).unwrap_or(Value::Null)
}

fn opt_i(v: Option<i64>) -> Value {
    v.map(Value::from).unwrap_or(Value::Null)
}

// ------------------------------------------------------------------------------------------- numbers
/// `_w`: finite, non-negative number or None (bools and junk -> None).
pub fn w(x: &Value) -> Option<f64> {
    if x.is_null() || x.is_boolean() {
        return None;
    }
    py::to_float(x).filter(|v| v.is_finite() && *v >= 0.0)
}

/// `_fin`: any finite number.
pub fn fin(x: &Value) -> Option<f64> {
    if x.is_null() || x.is_boolean() {
        return None;
    }
    py::to_float(x).filter(|v| v.is_finite())
}

/// `_reps` as a float: the integral value `max(0, int(float(x or 0)))` (junk -> 0).
pub fn reps_f(x: &Value) -> f64 {
    if x.is_boolean() || !py::truthy(x) {
        return 0.0;
    }
    match py::to_float(x) {
        Some(f) if f.is_finite() => f.trunc().max(0.0),
        _ => 0.0,
    }
}

/// `_reps` as a JSON int.
pub fn reps(x: &Value) -> Value {
    int_val(reps_f(x))
}

/// `_bool`
pub fn bool_(x: &Value) -> bool {
    match x {
        Value::String(s) => matches!(py::lower(py::strip(s)).as_str(), "1" | "true" | "yes"),
        Value::Bool(_) | Value::Number(_) => py::truthy(x),
        _ => false,
    }
}

/// `_int_clamp`
pub fn int_clamp(x: &Value, lo: i64, hi: i64, default: Option<i64>) -> Option<i64> {
    if x.is_null() || x.is_boolean() {
        return default;
    }
    match py::to_float(x) {
        Some(v) if v.is_finite() => Some(int_of(v).min(hi).max(lo)),
        _ => default,
    }
}

fn pos(x: &Value, hi: f64) -> Option<f64> {
    fin(x).filter(|v| 0.0 < *v && *v <= hi)
}

fn nonneg(x: &Value, hi: f64) -> Option<f64> {
    fin(x).filter(|v| 0.0 <= *v && *v <= hi)
}

/// `_secs`-style `min(int(v), cap)` for a non-negative finite v.
fn int_cap(v: f64, cap: i64) -> i64 {
    int_of(v).min(cap)
}

/// Python `max()` over floats (first maximum wins).
fn py_max(xs: &[f64]) -> Option<f64> {
    let mut it = xs.iter();
    let mut m = *it.next()?;
    for x in it {
        if *x > m {
            m = *x;
        }
    }
    Some(m)
}

// ------------------------------------------------------------------------------------------- strings
/// `_s(x, limit)`
pub fn s_(x: &Value, limit: usize) -> String {
    match x {
        Value::Null | Value::Object(_) | Value::Array(_) => String::new(),
        Value::String(s) => py::cut(s, limit).to_string(),
        _ => py::cut(&py::to_str(x), limit).to_string(),
    }
}

pub fn clean_description(x: &Value, limit: usize) -> String {
    s_(x, limit)
}

fn full_match(s: &str, f: impl Fn(&str) -> bool) -> bool {
    py::before_final_nl(s).iter().any(|t| f(t))
}

/// `'#RRGGBB'` kept as given (re.match: a final newline passes too); else None.
pub fn clean_color(x: &Value) -> Value {
    match x {
        Value::String(s)
            if full_match(s, |t| {
                t.len() == 7 && t.starts_with('#') && t[1..].bytes().all(|b| b.is_ascii_hexdigit())
            }) =>
        {
            x.clone()
        }
        _ => Value::Null,
    }
}

pub fn clean_icon(x: &Value) -> Value {
    match x {
        Value::String(s)
            if full_match(s, |t| {
                (1..=40).contains(&t.len())
                    && t.bytes()
                        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
            }) =>
        {
            x.clone()
        }
        _ => Value::Null,
    }
}

/// `\d{4}-\d{2}-\d{2}` over chars (Unicode digits).
fn date_shape(t: &str) -> bool {
    let c: Vec<char> = t.chars().collect();
    c.len() == 10
        && c[4] == '-'
        && c[7] == '-'
        && c.iter()
            .enumerate()
            .all(|(i, ch)| i == 4 || i == 7 || py::is_digit(*ch))
}

/// `valid_date`: fullmatch `\d{4}-\d{2}-\d{2}` then `datetime.strptime(x, "%Y-%m-%d")`.
pub fn valid_date(x: &Value) -> bool {
    let Value::String(s) = x else { return false };
    if !date_shape(s) {
        return false;
    }
    let c: Vec<char> = s.chars().collect();
    let year = c[0..4]
        .iter()
        .fold(0u32, |a, ch| a * 10 + py::decimal(*ch).unwrap_or(0));
    // %m: 1[0-2]|0[1-9] (ASCII); %d: 3[01]|[12]\d|0[1-9] (first digit ASCII)
    let month = match (c[5], c[6]) {
        ('1', '0'..='2') | ('0', '1'..='9') => (c[5] as u32 - 48) * 10 + (c[6] as u32 - 48),
        _ => return false,
    };
    let day = match (c[8], c[9]) {
        ('3', '0'..='1') | ('0', '1'..='9') => (c[8] as u32 - 48) * 10 + (c[9] as u32 - 48),
        ('1' | '2', d) if py::is_digit(d) => (c[8] as u32 - 48) * 10 + py::decimal(d).unwrap_or(0),
        _ => return false,
    };
    year >= 1 && chrono::NaiveDate::from_ymd_opt(year as i32, month, day).is_some()
}

pub fn clean_mark_kind(x: &Value) -> String {
    let k = match x {
        Value::String(s) => py::lower(py::strip(s)),
        _ => String::new(),
    };
    if MARK_KINDS.contains(&k.as_str()) {
        k
    } else {
        "other".into()
    }
}

pub fn clean_loc_kind(x: &Value) -> String {
    let k = match x {
        Value::String(s) => py::lower(py::strip(s)),
        _ => String::new(),
    };
    if LOC_KINDS.contains(&k.as_str()) {
        k
    } else {
        "gym".into()
    }
}

/// `_id_or_none`
pub fn id_or_none(x: &Value) -> Value {
    let s = match x {
        Value::String(s) => py::cut(s, 100).to_string(),
        Value::Null | Value::Bool(_) | Value::Object(_) | Value::Array(_) => return Value::Null,
        _ => py::cut(&py::to_str(x), 100).to_string(),
    };
    if s.is_empty() {
        Value::Null
    } else {
        Value::String(s)
    }
}

/// `_str_or_none` (main.py)
pub fn str_or_none(x: &Value) -> Value {
    match x {
        Value::String(s) if !s.is_empty() => x.clone(),
        Value::Null | Value::Object(_) | Value::Array(_) => Value::Null,
        _ => {
            let s = py::to_str(x);
            if s.is_empty() {
                Value::Null
            } else {
                Value::String(s)
            }
        }
    }
}

pub fn clean_muscles(x: &Value) -> Vec<Value> {
    let mut out: Vec<String> = Vec::new();
    if let Value::Array(a) = x {
        for m in a {
            let k = match m {
                Value::String(s) => py::lower(py::strip(s)),
                _ => String::new(),
            };
            let ok = (1..=40).contains(&k.chars().count())
                && k.bytes().all(|b| b.is_ascii_lowercase() || b == b'_');
            if ok && !out.contains(&k) {
                out.push(k);
            }
            if out.len() >= MAX_MUSCLES {
                break;
            }
        }
    }
    out.into_iter().map(Value::String).collect()
}

// ------------------------------------------------------------------------------------------- machines
pub fn clean_weight_rules(raw: &Value) -> Obj {
    let empty = Map::new();
    let r = raw.as_object().unwrap_or(&empty);
    let mut out = r.clone();
    let step = pos(get(r, "step_kg"), MAX_KG);
    let (mut mn, mut mx) = (
        nonneg(get(r, "min_kg"), MAX_KG),
        nonneg(get(r, "max_kg"), MAX_KG),
    );
    if let (Some(a), Some(b)) = (mn, mx) {
        if a > b {
            mn = None;
            mx = None;
        }
    }
    let cust = match get(r, "custom_kg") {
        Value::Array(a) => {
            let vals: Vec<Value> = a
                .iter()
                .take(500)
                .filter_map(|x| nonneg(x, MAX_KG))
                .map(fval)
                .collect();
            if vals.is_empty() {
                Value::Null
            } else {
                Value::Array(vals)
            }
        }
        _ => Value::Null,
    };
    out.insert("step_kg".into(), fval(step.unwrap_or(1.0)));
    out.insert("min_kg".into(), opt_f(mn));
    out.insert("max_kg".into(), opt_f(mx));
    let t = get(r, "type");
    out.insert(
        "type".into(),
        if is_in(t, &WEIGHT_TYPES) {
            t.clone()
        } else {
            json!("stack")
        },
    );
    out.insert("custom_kg".into(), cust);
    out
}

pub fn clean_cardio_rules(raw: &Value) -> Option<Obj> {
    let r = raw.as_object()?;
    let mut out = r.clone();
    for k in ["speed_step", "incline_step"] {
        out.insert(k.into(), fval(pos(get(r, k), 100.0).unwrap_or(0.5)));
    }
    Some(out)
}

pub fn clean_aliases(x: &Value) -> Vec<Value> {
    let mut al: Vec<String> = Vec::new();
    if let Value::Array(a) = x {
        for v in a {
            if let Value::String(s) = v {
                let t = py::strip(s);
                if !t.is_empty() {
                    let c = py::cut(t, 100).to_string();
                    if !al.contains(&c) {
                        al.push(c);
                    }
                }
            }
            if al.len() >= 30 {
                break;
            }
        }
    }
    al.into_iter().map(Value::String).collect()
}

// ------------------------------------------------------------------------------------------- exercises
pub fn is_cardio(e: &Obj) -> bool {
    let t = get(e, "type");
    if is_in(t, &["timed", "yoga"]) {
        return false;
    }
    if is_in(t, &["strength", "cardio"]) {
        return s_eq(t, "cardio");
    }
    s_eq(get(e, "category"), "cardio")
}

pub fn is_timed(e: &Obj) -> bool {
    s_eq(get(e, "type"), "timed")
}

pub fn is_yoga(e: &Obj) -> bool {
    s_eq(get(e, "type"), "yoga")
}

pub fn clean_timed(raw: &Value) -> Obj {
    let mut sets = Vec::new();
    if let Value::Array(a) = vget(raw, "sets") {
        for s in a {
            if !s.is_object() {
                continue;
            }
            let (t, ac) = (w(vget(s, "target_s")), w(vget(s, "actual_s")));
            sets.push(
                json!({"target_s": t.map(|v| int_cap(v, 86400)).unwrap_or(0),
                             "actual_s": opt_i(ac.map(|v| int_cap(v, 86400)))}),
            );
            if sets.len() >= MAX_SETS {
                break;
            }
        }
    }
    let mut o = Map::new();
    o.insert("sets".into(), Value::Array(sets));
    o
}

pub fn clean_cardio(raw: &Value, name: &str) -> Obj {
    let act = match vget(raw, "activity") {
        Value::String(s) => py::strip(s).to_string(),
        Value::Null => String::new(),
        v => py::to_str(v),
    };
    let dur = w(vget(raw, "duration_s"));
    let a = if !act.is_empty() {
        act
    } else {
        name.to_string()
    };
    let mut o = Map::new();
    o.insert("activity".into(), Value::String(a));
    o.insert("incline".into(), opt_f(w(vget(raw, "incline"))));
    o.insert("speed_kmh".into(), opt_f(w(vget(raw, "speed_kmh"))));
    o.insert("distance_km".into(), opt_f(w(vget(raw, "distance_km"))));
    o.insert("duration_s".into(), dur.map(int_val).unwrap_or(Value::Null));
    o
}

/// `str(e.get("name") or "")`
fn name_of(e: &Obj) -> String {
    let n = get(e, "name");
    if py::truthy(n) {
        py::to_str(n)
    } else {
        String::new()
    }
}

pub fn set_list_of(e: &Obj) -> Vec<Value> {
    if is_cardio(e) || is_yoga(e) || is_timed(e) {
        return vec![];
    }
    let mut out: Vec<Value> = Vec::new();
    if let Value::Array(a) = get(e, "set_list") {
        for s in a {
            if let Value::Object(so) = s {
                let mut item = Map::new();
                item.insert("reps".into(), reps(get(so, "reps")));
                item.insert("weight_kg".into(), opt_f(w(get(so, "weight_kg"))));
                if let Value::String(d) = get(so, "done_at") {
                    let n = py::clen(d);
                    if n > 0 && n <= 40 {
                        item.insert("done_at".into(), Value::String(d.clone()));
                    }
                }
                for flag in ["reps_manual", "weight_manual"] {
                    if get(so, flag) == &Value::Bool(true) {
                        item.insert(flag.into(), Value::Bool(true));
                    }
                }
                out.push(Value::Object(item));
            }
            if out.len() >= MAX_SETS {
                break;
            }
        }
    }
    if !out.is_empty() {
        return out;
    }
    let n = reps_f(get(e, "sets")).min(MAX_SETS as f64) as i64;
    let r = reps(get(e, "reps"));
    let wk = opt_f(w(get(e, "weight_kg")));
    (0..n)
        .map(|_| json!({"reps": r.clone(), "weight_kg": wk.clone()}))
        .collect()
}

fn with_summary_core(e: &Obj) -> Obj {
    let mut out = e.clone();
    out.insert("done".into(), Value::Bool(bool_(get(e, "done"))));
    out.insert(
        "description".into(),
        Value::String(clean_description(get(e, "description"), EX_DESC_MAX)),
    );
    if is_cardio(e) {
        out.insert("type".into(), json!("cardio"));
        out.shift_remove("set_list");
        out.insert(
            "cardio".into(),
            Value::Object(clean_cardio(get(e, "cardio"), &name_of(e))),
        );
        out.shift_remove("timed");
        out.shift_remove("yoga");
        out.insert("sets".into(), reps(get(e, "sets")));
        out.insert("reps".into(), reps(get(e, "reps")));
        out.insert("weight_kg".into(), Value::Null);
        return out;
    }
    if is_yoga(e) {
        out.shift_remove("set_list");
        out.shift_remove("cardio");
        out.shift_remove("timed");
        let y = clean_yoga(get(e, "yoga"), &name_of(e), get(e, "timed"));
        let sets = y.get("sets").cloned().unwrap_or(Value::Null);
        out.insert("yoga".into(), Value::Object(y));
        out.insert("sets".into(), sets);
        out.insert("reps".into(), json!(0));
        out.insert("weight_kg".into(), Value::Null);
        return out;
    }
    if is_timed(e) {
        out.shift_remove("set_list");
        out.shift_remove("cardio");
        out.shift_remove("yoga");
        let t = clean_timed(get(e, "timed"));
        let n = t
            .get("sets")
            .and_then(|s| s.as_array())
            .map(|a| a.len())
            .unwrap_or(0);
        out.insert("timed".into(), Value::Object(t));
        out.insert("sets".into(), json!(n));
        out.insert("reps".into(), json!(0));
        out.insert("weight_kg".into(), Value::Null);
        return out;
    }
    out.insert("type".into(), json!("strength"));
    out.shift_remove("cardio");
    out.shift_remove("timed");
    out.shift_remove("yoga");
    let sl = set_list_of(e);
    if !sl.is_empty() {
        let ws: Vec<f64> = sl
            .iter()
            .filter_map(|s| vget(s, "weight_kg").as_f64())
            .collect();
        let first = vget(&sl[0], "reps").clone();
        let n = sl.len();
        out.insert("set_list".into(), Value::Array(sl));
        out.insert("sets".into(), json!(n));
        out.insert("reps".into(), first);
        out.insert("weight_kg".into(), opt_f(py_max(&ws)));
    } else {
        out.insert("set_list".into(), Value::Array(sl));
    }
    out
}

/// `with_summary` (also the read-time derivation for old rows).
pub fn with_summary(e: &Obj) -> Obj {
    let mut out = with_summary_core(e);
    for k in ["def_id", "machine_id"] {
        if e.contains_key(k) {
            out.insert(k.into(), id_or_none(get(e, k)));
        }
    }
    if e.contains_key("muscles") {
        out.insert(
            "muscles".into(),
            Value::Array(clean_muscles(get(e, "muscles"))),
        );
    }
    out
}

/// `normalize_exercise`: None for non-dict garbage.
pub fn normalize_exercise(raw: &Value) -> Option<Obj> {
    let r = raw.as_object()?;
    let mut out = r.clone();
    for k in ["id", "name", "equipment"] {
        let v = match get(r, k) {
            Value::String(s) => s.clone(),
            Value::Null => String::new(),
            x => py::to_str(x),
        };
        out.insert(k.into(), Value::String(v));
    }
    let cat = get(r, "category");
    out.insert(
        "category".into(),
        if is_in(cat, &["weight_training", "bodyweight", "cardio", "other"]) {
            cat.clone()
        } else {
            json!("other")
        },
    );
    let wk = get(r, "weight_kg");
    out.insert(
        "weight_kg".into(),
        if wk.is_null() {
            Value::Null
        } else {
            opt_f(w(wk))
        },
    );
    for k in ["reps", "sets"] {
        out.insert(k.into(), reps(get(r, k)));
    }
    Some(with_summary(&out))
}

/// `clean_exercises` (main.py): JSON text for the `exercises` column.
pub fn clean_exercises(items: &[Value]) -> String {
    let v: Vec<Value> = items
        .iter()
        .filter_map(normalize_exercise)
        .map(Value::Object)
        .collect();
    pyjson::dumps(&Value::Array(v))
}

/// `_exercises(r)` (main.py): read-time list of exercises from the column text.
pub fn exercises_of(raw: &Value) -> Vec<Value> {
    let text = match raw {
        Value::String(s) if !s.is_empty() => s.as_str(),
        _ => "[]",
    };
    match serde_json::from_str::<Value>(text) {
        Ok(Value::Array(a)) => a
            .iter()
            .filter_map(|e| e.as_object())
            .map(|e| Value::Object(with_summary(e)))
            .collect(),
        _ => vec![],
    }
}

// ------------------------------------------------------------------------------------------- yoga
pub fn clean_kind(x: &Value) -> &'static str {
    if s_eq(x, "yoga") {
        "yoga"
    } else {
        "gym"
    }
}

fn clean_names(raw: &Value, fallback: &str) -> Obj {
    let owned;
    let r: &Value = match raw {
        Value::String(_) => {
            owned = json!({"en": raw.clone()});
            &owned
        }
        _ => raw,
    };
    let mut out = Map::new();
    for k in ["sa", "te", "en"] {
        out.insert(
            k.into(),
            Value::String(py::strip(&s_(vget(r, k), YOGA_NAME_MAX)).to_string()),
        );
    }
    let any = out.values().any(py::truthy);
    if !any && !fallback.is_empty() {
        out.insert(
            "en".into(),
            Value::String(py::strip(py::cut(fallback, YOGA_NAME_MAX)).to_string()),
        );
    }
    out
}

fn clean_pose(p: &Value, fallback_name: &str) -> Option<Obj> {
    let po = p.as_object()?;
    let mut out: Obj = po
        .iter()
        .filter(|(k, _)| !matches!(k.as_str(), "name" | "target_s" | "actual_s"))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    let key = match get(po, "key") {
        Value::String(s) => {
            let t = py::cut(py::strip(s), 100);
            if t.is_empty() {
                Value::Null
            } else {
                Value::String(t.to_string())
            }
        }
        _ => Value::Null,
    };
    out.insert("key".into(), key);
    let mut names = get(po, "names").clone();
    if names.is_null() {
        if let Value::String(n) = get(po, "name") {
            names = json!({"en": n});
        }
    }
    out.insert(
        "names".into(),
        Value::Object(clean_names(&names, fallback_name)),
    );
    let hold = if !get(po, "hold_s").is_null() {
        get(po, "hold_s")
    } else {
        get(po, "target_s")
    };
    out.insert(
        "hold_s".into(),
        opt_i(int_clamp(hold, 1, 86400, Some(YOGA_DEFAULT_HOLD))),
    );
    out.insert(
        "description".into(),
        Value::String(s_(get(po, "description"), EX_DESC_MAX)),
    );
    Some(out)
}

fn clean_results(raw: &Value, sets: i64, npos: usize) -> Value {
    let Value::Array(a) = raw else {
        return Value::Null;
    };
    let mut rows = Vec::new();
    for row in a.iter().take(sets.max(0) as usize) {
        let cells: &[Value] = match row {
            Value::Array(c) => c,
            _ => &[],
        };
        let mut r: Vec<Value> = cells
            .iter()
            .take(npos)
            .map(|c| opt_i(int_clamp(c, 0, 86400, None)))
            .collect();
        for _ in 0..npos.saturating_sub(cells.len()) {
            r.push(Value::Null);
        }
        rows.push(Value::Array(r));
    }
    if rows.is_empty() {
        Value::Null
    } else {
        Value::Array(rows)
    }
}

/// `(raw.get("poses") or [])[:100]` (a str iterates its characters: none is a dict; other truthy non-lists make
/// Python raise TypeError -> 500, treated as empty here).
fn poses_slice(raw: &Obj) -> &[Value] {
    match get(raw, "poses") {
        Value::Array(a) => &a[..a.len().min(MAX_YOGA_POSES)],
        _ => &[],
    }
}

fn legacy_block(raw: &Obj, name: &str) -> Obj {
    let kind = get(raw, "kind");
    let mut o = Map::new();
    if s_eq(kind, "flow") || (!s_eq(kind, "pose") && get(raw, "poses").is_array()) {
        let src = poses_slice(raw);
        let poses: Vec<Value> = src
            .iter()
            .filter(|p| p.is_object())
            .filter_map(|p| clean_pose(p, ""))
            .map(Value::Object)
            .collect();
        let actual: Vec<Value> = src
            .iter()
            .filter(|p| p.is_object())
            .map(|p| opt_i(int_clamp(vget(p, "actual_s"), 0, 86400, None)))
            .collect();
        let sets = int_clamp(get(raw, "rounds"), 1, 1000, Some(1)).unwrap_or(1);
        let mut results = Value::Null;
        if actual.iter().any(|a| !a.is_null()) {
            let mut done = int_clamp(get(raw, "rounds_done"), 0, 1000, Some(0)).unwrap_or(0);
            if done == 0 {
                done = 1;
            }
            results = Value::Array(
                (0..done.min(sets))
                    .map(|_| Value::Array(actual.clone()))
                    .collect(),
            );
        }
        o.insert("poses".into(), Value::Array(poses));
        o.insert("sets".into(), json!(sets));
        o.insert("transition_s".into(), json!(YOGA_DEFAULT_TRANSITION));
        o.insert("results".into(), results);
        return o;
    }
    let raw_sets: Vec<&Value> = match get(raw, "sets") {
        Value::Array(a) => a.iter().filter(|s| s.is_object()).collect(),
        _ => vec![],
    };
    if raw_sets.is_empty() {
        o.insert("poses".into(), json!([]));
        o.insert("sets".into(), json!(1));
        o.insert("transition_s".into(), json!(YOGA_DEFAULT_TRANSITION));
        o.insert("results".into(), Value::Null);
        return o;
    }
    let first = int_clamp(
        vget(raw_sets[0], "target_s"),
        1,
        86400,
        Some(YOGA_DEFAULT_HOLD),
    )
    .unwrap_or(YOGA_DEFAULT_HOLD);
    let sets = raw_sets.len().min(1000);
    let acts: Vec<Value> = raw_sets[..sets]
        .iter()
        .map(|s| opt_i(int_clamp(vget(s, "actual_s"), 0, 86400, None)))
        .collect();
    let mut pose = Map::new();
    pose.insert("key".into(), Value::Null);
    pose.insert(
        "names".into(),
        Value::Object(clean_names(
            &Value::Null,
            if name.is_empty() { "Pose" } else { name },
        )),
    );
    pose.insert("hold_s".into(), json!(first));
    pose.insert("description".into(), json!(""));
    let sides = get(raw, "sides");
    if is_in(sides, &["none", "left_right"]) && !s_eq(sides, "none") {
        pose.insert("sides".into(), sides.clone());
    }
    let results = if acts.iter().any(|a| !a.is_null()) {
        Value::Array(acts.into_iter().map(|a| Value::Array(vec![a])).collect())
    } else {
        Value::Null
    };
    o.insert("poses".into(), Value::Array(vec![Value::Object(pose)]));
    o.insert("sets".into(), json!(sets));
    o.insert("transition_s".into(), json!(YOGA_DEFAULT_TRANSITION));
    o.insert("results".into(), results);
    o
}

fn is_legacy_yoga(raw: &Obj) -> bool {
    is_in(get(raw, "kind"), &["pose", "flow"])
        || get(raw, "sets").is_array()
        || raw.contains_key("rounds")
        || raw.contains_key("rounds_done")
}

/// `clean_yoga(raw, name, legacy_timed)`
pub fn clean_yoga(raw: &Value, name: &str, legacy_timed: &Value) -> Obj {
    let raw: Obj = match raw {
        Value::Object(o) => o.clone(),
        _ => {
            if legacy_timed.is_object() {
                let sets = clean_timed(legacy_timed)
                    .remove("sets")
                    .unwrap_or(json!([]));
                let mut m = Map::new();
                m.insert("kind".into(), json!("pose"));
                m.insert("sets".into(), sets);
                m
            } else {
                Map::new()
            }
        }
    };
    let legacy = is_legacy_yoga(&raw);
    let src = if legacy {
        legacy_block(&raw, name)
    } else {
        raw
    };
    let mut poses: Vec<Obj> = match get(&src, "poses") {
        Value::Array(a) => a
            .iter()
            .take(MAX_YOGA_POSES)
            .filter_map(|p| clean_pose(p, ""))
            .collect(),
        _ => vec![],
    };
    for (i, q) in poses.iter_mut().enumerate() {
        let empty = !q
            .get("names")
            .and_then(|n| n.as_object())
            .map(|n| n.values().any(py::truthy))
            .unwrap_or(false);
        if empty {
            if let Some(Value::Object(n)) = q.get_mut("names") {
                n.insert("en".into(), Value::String(format!("Pose {}", i + 1)));
            }
        }
    }
    let sets = int_clamp(get(&src, "sets"), 1, 1000, Some(1)).unwrap_or(1);
    let mut out: Obj = if legacy {
        Map::new()
    } else {
        src.iter()
            .filter(|(k, _)| !matches!(k.as_str(), "kind" | "sides" | "rounds" | "rounds_done"))
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect()
    };
    let npos = poses.len();
    let results = clean_results(get(&src, "results"), sets, npos);
    let trans = int_clamp(
        get(&src, "transition_s"),
        0,
        3600,
        Some(YOGA_DEFAULT_TRANSITION),
    )
    .unwrap_or(YOGA_DEFAULT_TRANSITION);
    out.insert(
        "poses".into(),
        Value::Array(poses.into_iter().map(Value::Object).collect()),
    );
    out.insert("sets".into(), json!(sets));
    out.insert("transition_s".into(), json!(trans));
    out.insert("results".into(), results);
    out
}

/// `apply_kind_yoga(d)` in place.
pub fn apply_kind_yoga(d: &mut Obj) {
    let kind = clean_kind(get(d, "kind"));
    d.insert("kind".into(), json!(kind));
    if kind == "yoga" {
        let y = clean_yoga(get(d, "yoga"), "", &NULL);
        d.insert("yoga".into(), Value::Object(y));
    } else {
        d.shift_remove("yoga");
    }
}

// ------------------------------------------------------------------------------------------- check-in, media
/// `MEDIA_ID_RE.match`: `^[0-9a-fA-F][0-9a-fA-F-]{7,63}$`
fn media_id_ok(s: &str) -> bool {
    full_match(s, |t| {
        let b = t.as_bytes();
        (8..=64).contains(&b.len())
            && b[0].is_ascii_hexdigit()
            && b[1..].iter().all(|c| c.is_ascii_hexdigit() || *c == b'-')
    })
}

/// `_ts`: normalised ISO or None (str only).
pub fn ts_(x: &Value) -> Option<String> {
    match x {
        Value::String(s) if !py::strip(s).is_empty() => gb_core::time::norm_ts(py::strip(s)),
        _ => None,
    }
}

pub fn clean_media_refs(raw: &Value, kind: &str) -> Vec<Value> {
    let mut out = Vec::new();
    if let Value::Array(a) = raw {
        for r in a {
            let Value::Object(ro) = r else { continue };
            let Value::String(id) = get(ro, "id") else {
                continue;
            };
            if !media_id_ok(id) {
                continue;
            }
            let (b, d) = (w(get(ro, "bytes")), w(get(ro, "duration_s")));
            let ca = get(ro, "created_at");
            let mut m = Map::new();
            m.insert("id".into(), Value::String(id.to_lowercase()));
            m.insert("kind".into(), json!(kind));
            m.insert("mime".into(), Value::String(s_(get(ro, "mime"), 100)));
            m.insert("bytes".into(), b.map(int_val).unwrap_or(json!(0)));
            m.insert("duration_s".into(), d.map(int_val).unwrap_or(Value::Null));
            m.insert(
                "created_at".into(),
                Value::String(ts_(ca).unwrap_or_else(|| s_(ca, 40))),
            );
            out.push(Value::Object(m));
            if out.len() >= 100 {
                break;
            }
        }
    }
    out
}

pub fn clean_checkin(raw: &Value) -> Option<Value> {
    let r = raw.as_object()?;
    let wt = fin(get(r, "body_weight_kg")).filter(|v| 0.0 < *v && *v <= 700.0);
    let at = get(r, "at");
    let at_v = match ts_(at) {
        Some(t) => Value::String(t),
        None => {
            let s = s_(at, 40);
            if s.is_empty() {
                Value::Null
            } else {
                Value::String(s)
            }
        }
    };
    let mut m = Map::new();
    m.insert("body_weight_kg".into(), opt_f(wt));
    m.insert("note".into(), Value::String(s_(get(r, "note"), 5000)));
    m.insert(
        "photos".into(),
        Value::Array(clean_media_refs(get(r, "photos"), "photo")),
    );
    m.insert(
        "voice".into(),
        Value::Array(clean_media_refs(get(r, "voice"), "voice")),
    );
    m.insert(
        "videos".into(),
        Value::Array(clean_media_refs(get(r, "videos"), "video")),
    );
    m.insert("at".into(), at_v);
    Some(Value::Object(m))
}

// ------------------------------------------------------------------------------------------- extras (main.py)
fn clean_kind_extra(mut extra: Obj) -> Obj {
    let kind = clean_kind(get(&extra, "kind"));
    extra.shift_remove("kind");
    if kind != "yoga" {
        extra.shift_remove("yoga");
    } else {
        let y = clean_yoga(get(&extra, "yoga"), "", &NULL);
        extra.insert("kind".into(), json!("yoga"));
        extra.insert("yoga".into(), Value::Object(y));
    }
    extra
}

/// Workout `extra` (unknown keys; kind/yoga; check-in).
pub fn clean_extra(extra: &Obj) -> Obj {
    let mut extra = clean_kind_extra(extra.clone());
    if extra.contains_key("checkin") {
        match clean_checkin(get(&extra, "checkin")) {
            None => {
                extra.shift_remove("checkin");
            }
            Some(ci) => {
                extra.insert("checkin".into(), ci);
            }
        }
    }
    extra
}

/// `_est_min`
pub fn est_min(x: &Value) -> Option<i64> {
    fin(x).filter(|v| (0.0..=100000.0).contains(v)).map(int_of)
}

pub fn clean_routine_extra(extra: &Obj) -> Obj {
    let mut extra = clean_kind_extra(extra.clone());
    if extra.contains_key("estimated_min") {
        match est_min(get(&extra, "estimated_min")) {
            None => {
                extra.shift_remove("estimated_min");
            }
            Some(v) => {
                extra.insert("estimated_min".into(), json!(v));
            }
        }
    }
    extra
}

/// `_coord`
pub fn coord(x: &Value, lim: f64) -> Option<f64> {
    fin(x).filter(|v| v.abs() <= lim)
}

// ------------------------------------------------------------------------------------------- food
pub const FOOD_EXTRA_MAX: usize = 8 * 1024;
pub const FOOD_EXTRA_DEPTH: usize = 8;
pub const FOOD_NUM_MAX: f64 = 100000.0;
pub const FOOD_NUM_KEYS: [&str; 5] = ["sugars_g", "fiber_g", "salt_g", "sat_fat_g", "grams"];
const FOOD_KNOWN: [&str; 18] = [
    "id",
    "date",
    "time",
    "meal",
    "name",
    "quantity",
    "calories",
    "protein_g",
    "carbs_g",
    "fat_g",
    "barcode",
    "source",
    "updated_at",
    "deleted",
    "user_id",
    "device_id",
    "server_modified",
    "extra",
];

/// `_food_num`: Some(value) when ok (None kept as null), None when the key must be dropped.
fn food_num(x: &Value) -> Option<Value> {
    if x.is_null() {
        return Some(Value::Null);
    }
    w(x).filter(|v| *v <= FOOD_NUM_MAX).map(fval)
}

fn json_safe(x: &Value, depth: usize) -> Value {
    match x {
        Value::Object(_) | Value::Array(_) if depth >= FOOD_EXTRA_DEPTH => Value::Null,
        Value::Object(o) => Value::Object(
            o.iter()
                .map(|(k, v)| (k.clone(), json_safe(v, depth + 1)))
                .collect(),
        ),
        Value::Array(a) => Value::Array(a.iter().map(|v| json_safe(v, depth + 1)).collect()),
        _ => x.clone(),
    }
}

fn clean_portion(p: &Value, keep_unknown: bool) -> Option<Obj> {
    let po = p.as_object()?;
    let mut out = Map::new();
    for (k, v) in po {
        match k.as_str() {
            "kind" | "basis" | "unit" => match v {
                Value::String(s) => {
                    out.insert(k.clone(), Value::String(py::cut(s, 20).to_string()));
                }
                Value::Null => {
                    out.insert(k.clone(), Value::Null);
                }
                _ => {}
            },
            "value" | "pack_g" => {
                if let Some(n) = food_num(v) {
                    out.insert(k.clone(), n);
                }
            }
            "approx" => {
                if v.is_boolean() {
                    out.insert(k.clone(), v.clone());
                }
            }
            _ => {
                if keep_unknown {
                    out.insert(k.clone(), json_safe(v, 1));
                }
            }
        }
    }
    Some(out)
}

/// `clean_food_extra`: JSON text (ensure_ascii=False) for the food `extra` column.
pub fn clean_food_extra(extra: &Obj) -> String {
    let src: Vec<(&String, &Value)> = extra
        .iter()
        .filter(|(k, _)| !FOOD_KNOWN.contains(&k.as_str()))
        .collect();
    let build = |keep: bool| -> Value {
        let mut out = Map::new();
        for (k, v) in &src {
            if FOOD_NUM_KEYS.contains(&k.as_str()) {
                if let Some(n) = food_num(v) {
                    out.insert((*k).clone(), n);
                }
            } else if k.as_str() == "portion" {
                if let Some(p) = clean_portion(v, keep) {
                    out.insert((*k).clone(), Value::Object(p));
                }
            } else if keep {
                out.insert((*k).clone(), json_safe(v, 0));
            }
        }
        Value::Object(out)
    };
    let text = pyjson::dumps_utf8(&build(true));
    if text.len() > FOOD_EXTRA_MAX {
        return pyjson::dumps_utf8(&build(false));
    }
    text
}

/// `_DATE_RE.match` (Unicode `\d`, final newline allowed).
fn food_date_ok(s: &str) -> bool {
    full_match(s, date_shape)
}

/// `_TIME_RE.match`: `([01]\d|2[0-3]):[0-5]\d`
fn food_time_ok(s: &str) -> bool {
    full_match(s, |t| {
        let c: Vec<char> = t.chars().collect();
        c.len() == 5
            && ((matches!(c[0], '0' | '1') && py::is_digit(c[1]))
                || (c[0] == '2' && matches!(c[1], '0'..='3')))
            && c[2] == ':'
            && matches!(c[3], '0'..='5')
            && py::is_digit(c[4])
    })
}

/// `clean_food(raw, fallback_date)`: (column, value) pairs, in Python's order.
pub fn clean_food(raw: &Obj, fallback_date: &str) -> Vec<(&'static str, Value)> {
    let cal = w(get(raw, "calories"));
    let date = match get(raw, "date") {
        Value::String(s) if food_date_ok(s) => s.clone(),
        _ => py::cut(fallback_date, 10).to_string(),
    };
    let tm = match get(raw, "time") {
        Value::String(s) if food_time_ok(s) => s.clone(),
        _ => String::new(),
    };
    let bc_all: String = s_(get(raw, "barcode"), 40)
        .chars()
        .filter(|c| py::is_digit(*c))
        .collect();
    let bc = py::cut(&bc_all, 32).to_string();
    let qty = py::strip(&s_(get(raw, "quantity"), 100)).to_string();
    let meal = get(raw, "meal");
    let source = get(raw, "source");
    vec![
        ("date", Value::String(date)),
        ("time", Value::String(tm)),
        (
            "meal",
            if is_in(meal, &MEALS) {
                meal.clone()
            } else {
                json!("other")
            },
        ),
        (
            "name",
            Value::String(py::strip(&s_(get(raw, "name"), 200)).to_string()),
        ),
        (
            "quantity",
            if qty.is_empty() {
                Value::Null
            } else {
                Value::String(qty)
            },
        ),
        (
            "calories",
            fval(
                cal.map(|c| if 100000.0 < c { 100000.0 } else { c })
                    .unwrap_or(0.0),
            ),
        ),
        ("protein_g", opt_f(w(get(raw, "protein_g")))),
        ("carbs_g", opt_f(w(get(raw, "carbs_g")))),
        ("fat_g", opt_f(w(get(raw, "fat_g")))),
        (
            "barcode",
            if bc.is_empty() {
                Value::Null
            } else {
                Value::String(bc)
            },
        ),
        (
            "source",
            if is_in(source, &["manual", "openfoodfacts"]) {
                source.clone()
            } else {
                json!("manual")
            },
        ),
    ]
}

/// `_extra_json(item, known)` for machines / exercise_defs: unknown keys minus user_id/device_id/server_modified.
pub fn extra_json(extra: &Obj) -> String {
    let ex: Obj = extra
        .iter()
        .filter(|(k, _)| !matches!(k.as_str(), "user_id" | "device_id" | "server_modified"))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    pyjson::dumps(&Value::Object(ex))
}

/// `derive_status`
pub fn derive_status(status: &Value, start_at: &Value, end_at: &Value) -> String {
    if let Value::String(s) = status {
        if STATUSES.contains(&s.as_str()) {
            return s.clone();
        }
    }
    if py::truthy(end_at) {
        "done".into()
    } else if py::truthy(start_at) {
        "running".into()
    } else {
        "planned".into()
    }
}
