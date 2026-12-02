//! Pure validation rules: product_rules.py (`clean_product`), food_rules.py (`clean_ingredient`, `clean_dish`, the
//! nutrient list) and food_review.py (`validate`). No I/O; inputs are parsed JSON values.
use crate::common::{fmt_g, py_repr, py_strip, truthy};
use gb_core::pyjson::float_value;
use serde_json::{Map, Value};
use std::collections::HashMap;
use std::sync::OnceLock;

fn present(v: Option<&Value>) -> Option<&Value> {
    v.filter(|x| !x.is_null())
}

/// A JSON number (not a bool) as f64.
fn num_of(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        _ => None,
    }
}

fn opt_str(o: Option<String>) -> Value {
    o.map(Value::String).unwrap_or(Value::Null)
}

fn opt_f(o: Option<f64>) -> Value {
    o.map(float_value).unwrap_or(Value::Null)
}

// ============================================================================================== products
pub const NUTRIENT_KEYS: [&str; 8] = [
    "kcal", "protein", "carbs", "fat", "sugars", "fiber", "salt", "sat_fat",
];
pub const NUTRIENT_COLS: [&str; 8] = [
    "kcal_100g",
    "protein_100g",
    "carbs_100g",
    "fat_100g",
    "sugars_100g",
    "fiber_100g",
    "salt_100g",
    "sat_fat_100g",
];
pub const STATES: [&str; 4] = ["none", "processing", "needs_photo", "ready"];
const SOURCES: [&str; 2] = ["openfoodfacts", "user"];
pub const SERVING_MAX: f64 = 5000.0;

fn nutrient_max(k: &str) -> f64 {
    if k == "kcal" {
        900.0
    } else {
        100.0
    }
}

fn text_limit(field: &str) -> usize {
    match field {
        "name" | "name_te" => 200,
        "brand" => 100,
        "quantity" => 50,
        "ingredients_text" | "ingredients_te" => 5000,
        "preservatives_text" => 2000,
        "analysis_note" => 500,
        _ => 0,
    }
}

/// `valid_barcode`: a string of 8-14 ASCII digits.
pub fn valid_barcode(v: Option<&Value>) -> bool {
    v.and_then(|x| x.as_str())
        .map(gb_core::util::is_barcode)
        .unwrap_or(false)
}

/// product_rules `clean_text`.
pub fn clean_text(x: Option<&Value>, field: &str) -> Result<Option<String>, String> {
    let Some(x) = present(x) else { return Ok(None) };
    let Some(s) = x.as_str() else {
        return Err(format!("{field} must be text"));
    };
    let multiline = matches!(
        field,
        "ingredients_text" | "ingredients_te" | "preservatives_text"
    );
    let s: String = s
        .chars()
        .filter(|&ch| (multiline && (ch == '\n' || ch == '\t')) || (ch >= ' ' && ch != '\x7f'))
        .collect();
    let s = py_strip(&s);
    let lim = text_limit(field);
    if s.chars().count() > lim {
        return Err(format!("{field} is longer than {lim} characters"));
    }
    Ok(if s.is_empty() {
        None
    } else {
        Some(s.to_string())
    })
}

/// product_rules `clean_num`.
pub fn clean_num(x: Option<&Value>, field: &str, hi: f64) -> Result<Option<f64>, String> {
    let Some(x) = present(x) else { return Ok(None) };
    let Some(v) = num_of(x) else {
        return Err(format!("{field} must be a number"));
    };
    if !v.is_finite() || !(0.0..=hi).contains(&v) {
        return Err(format!("{field} must be between 0 and {}", fmt_g(hi)));
    }
    Ok(Some(v))
}

/// product_rules `clean_product`: {column: value}; with `partial` only the keys present. Error = the message.
pub fn clean_product(
    body: &Value,
    partial: bool,
    admin: bool,
) -> Result<Map<String, Value>, String> {
    let Some(b) = body.as_object() else {
        return Err("body must be a JSON object".into());
    };
    let mut out = Map::new();
    for f in [
        "name",
        "brand",
        "quantity",
        "ingredients_text",
        "name_te",
        "ingredients_te",
    ] {
        if b.contains_key(f) || !partial {
            out.insert(f.into(), opt_str(clean_text(b.get(f), f)?));
        }
    }
    if b.contains_key("preservatives") || b.contains_key("preservatives_text") || !partial {
        let raw = if b.contains_key("preservatives") {
            b.get("preservatives")
        } else {
            b.get("preservatives_text")
        };
        out.insert(
            "preservatives_text".into(),
            opt_str(clean_text(raw, "preservatives_text")?),
        );
    }
    if b.contains_key("serving_size_g") || !partial {
        out.insert(
            "serving_size_g".into(),
            opt_f(clean_num(
                b.get("serving_size_g"),
                "serving_size_g",
                SERVING_MAX,
            )?),
        );
    }
    let empty = Map::new();
    let nut = match b.get("nutrients") {
        None | Some(Value::Null) => &empty,
        Some(Value::Object(m)) => m,
        Some(_) => return Err("nutrients must be an object".into()),
    };
    for (k, col) in NUTRIENT_KEYS.iter().zip(NUTRIENT_COLS) {
        if nut.contains_key(*k) || !partial {
            out.insert(
                col.into(),
                opt_f(clean_num(nut.get(*k), k, nutrient_max(k))?),
            );
        }
    }
    if b.contains_key("source") || !partial {
        let s = b
            .get("source")
            .and_then(|v| v.as_str())
            .filter(|s| SOURCES.contains(s))
            .unwrap_or("user");
        out.insert("source".into(), Value::String(s.into()));
    }
    if admin {
        if let Some(st) = b.get("analysis_state") {
            match st.as_str() {
                Some(s) if STATES.contains(&s) => {
                    out.insert("analysis_state".into(), Value::String(s.into()));
                }
                _ => {
                    return Err(format!(
                        "analysis_state must be one of: {}",
                        STATES.join(", ")
                    ))
                }
            }
        }
        if b.contains_key("analysis_note") {
            out.insert(
                "analysis_note".into(),
                opt_str(clean_text(b.get("analysis_note"), "analysis_note")?),
            );
        }
    }
    Ok(out)
}

/// All 8 nutrient columns NULL.
pub fn nutrition_empty(row: &Map<String, Value>) -> bool {
    NUTRIENT_COLS
        .iter()
        .all(|c| row.get(*c).map(|v| v.is_null()).unwrap_or(true))
}

// ============================================================================================ food rules
pub struct NutrientList {
    pub doc: Value,
    pub version: Value,
    pub keys: Vec<String>,
    pub max: HashMap<String, f64>,
}

static NUTRIENTS_JSON: &str = include_str!("../../../../server/data_assets/nutrients.json");

/// The fixed nutrient list (`server/data_assets/nutrients.json`, compiled in).
pub fn nutrients() -> &'static NutrientList {
    static N: OnceLock<NutrientList> = OnceLock::new();
    N.get_or_init(|| {
        let b = NUTRIENTS_JSON
            .strip_prefix('\u{feff}')
            .unwrap_or(NUTRIENTS_JSON);
        let doc: Value = serde_json::from_str(b).expect("nutrients.json is valid JSON");
        let mut keys = Vec::new();
        let mut max = HashMap::new();
        for n in doc["nutrients"]
            .as_array()
            .map(|a| a.as_slice())
            .unwrap_or(&[])
        {
            let k = n["key"].as_str().unwrap_or("").to_string();
            max.insert(k.clone(), n["max"].as_f64().unwrap_or(0.0));
            keys.push(k);
        }
        NutrientList {
            version: doc["version"].clone(),
            doc,
            keys,
            max,
        }
    })
}

pub const GROUPS: [&str; 19] = [
    "cereal",
    "millet",
    "pulse",
    "vegetable",
    "leafy_vegetable",
    "root_tuber",
    "fruit",
    "nut_seed",
    "spice",
    "oil_fat",
    "dairy",
    "egg",
    "meat",
    "fish",
    "sugar",
    "beverage",
    "condiment",
    "prepared",
    "other",
];
const ING_STATES: [&str; 3] = ["raw", "cooked", "prepared"];
pub const CONFIDENCE: [&str; 3] = ["draft", "verified", "estimated"];
const METHODS: [&str; 12] = [
    "raw",
    "boiled",
    "steamed",
    "pressure_cooked",
    "deep_fried",
    "shallow_fried",
    "roasted",
    "baked",
    "grilled",
    "sauteed",
    "just_heated",
    "fermented",
];
pub const DISH_CATEGORIES: [&str; 9] = [
    "breakfast",
    "rice_staples",
    "pappu_dal",
    "kura_curry",
    "pachadi_chutney",
    "snack",
    "sweet",
    "drink",
    "other",
];
const NAME_MAX: usize = 120;
const ALIAS_MAX: usize = 60;
const ALIASES_MAX: usize = 30;
const SOURCE_MAX: usize = 100;
const SOURCE_REF_MAX: usize = 500;
const NOTES_MAX: usize = 500;
const UNIT_WEIGHTS_MAX: usize = 20;
const DISH_INGREDIENTS_MAX: usize = 40;
pub const IMPORT_MAX: usize = 2000;

fn dish_methods() -> Vec<&'static str> {
    let mut v = METHODS.to_vec();
    v.push("mixed");
    v
}

/// `[a-z0-9][a-z0-9_]{1,63}` (full match).
pub fn id_ok(s: &str) -> bool {
    let b = s.as_bytes();
    (2..=64).contains(&b.len())
        && matches!(b[0], b'a'..=b'z' | b'0'..=b'9')
        && b[1..]
            .iter()
            .all(|c| matches!(c, b'a'..=b'z' | b'0'..=b'9' | b'_'))
}

/// `[a-z][a-z0-9 _-]{0,29}` (full match).
fn unit_ok(s: &str) -> bool {
    let b = s.as_bytes();
    (1..=30).contains(&b.len())
        && b[0].is_ascii_lowercase()
        && b[1..]
            .iter()
            .all(|c| matches!(c, b'a'..=b'z' | b'0'..=b'9' | b' ' | b'_' | b'-'))
}

/// `x in (tuple of str)` for any JSON value.
fn str_in(v: Option<&Value>, set: &[&str]) -> bool {
    v.and_then(|x| x.as_str())
        .map(|s| set.contains(&s))
        .unwrap_or(false)
}

fn ftext(
    x: Option<&Value>,
    field: &str,
    limit: usize,
    errs: &mut Vec<String>,
    required: bool,
) -> Option<String> {
    let Some(x) = present(x) else {
        if required {
            errs.push(format!("{field} is required"));
        }
        return None;
    };
    let Some(s) = x.as_str() else {
        errs.push(format!("{field} must be text"));
        return None;
    };
    let s: String = s.chars().filter(|&ch| ch >= ' ' && ch != '\x7f').collect();
    let s = py_strip(&s);
    if s.chars().count() > limit {
        errs.push(format!("{field} is longer than {limit} characters"));
        return None;
    }
    if s.is_empty() {
        if required {
            errs.push(format!("{field} is required"));
        }
        return None;
    }
    Some(s.to_string())
}

fn fnum(
    x: Option<&Value>,
    field: &str,
    lo: f64,
    hi: f64,
    errs: &mut Vec<String>,
    lo_open: bool,
) -> Option<f64> {
    let Some(v) = x.and_then(num_of) else {
        errs.push(format!("{field} must be a number"));
        return None;
    };
    if v.is_nan() || v.is_infinite() || v > hi || v < lo || (lo_open && v <= lo) {
        if lo_open {
            errs.push(format!(
                "{field} must be above {} (max {})",
                fmt_g(lo),
                fmt_g(hi)
            ));
        } else {
            errs.push(format!(
                "{field} must be between {} and {}",
                fmt_g(lo),
                fmt_g(hi)
            ));
        }
        return None;
    }
    Some(v)
}

fn fid(x: Option<&Value>, errs: &mut Vec<String>, field: &str) -> Option<String> {
    match x.and_then(|v| v.as_str()) {
        Some(s) if id_ok(s) => Some(s.to_string()),
        _ => {
            errs.push(format!("{field} must be 2-64 characters of a-z, 0-9 and _ (starting with a letter or digit)"));
            None
        }
    }
}

fn sorted_keys_joined<'a>(keys: impl Iterator<Item = &'a String>, max: usize) -> String {
    let mut v: Vec<&String> = keys.collect();
    v.sort();
    v.into_iter()
        .take(max)
        .map(|s| s.as_str())
        .collect::<Vec<_>>()
        .join(", ")
}

fn names(
    body: &Map<String, Value>,
    errs: &mut Vec<String>,
) -> (Option<String>, Option<String>, Vec<String>) {
    let Some(names) = body.get("names").and_then(|v| v.as_object()) else {
        errs.push("names must be an object {en, te, aliases}".into());
        return (None, None, vec![]);
    };
    let extra: Vec<&String> = names
        .keys()
        .filter(|k| !["en", "te", "aliases"].contains(&k.as_str()))
        .collect();
    if !extra.is_empty() {
        errs.push(format!(
            "unknown names key: {}",
            sorted_keys_joined(extra.into_iter(), usize::MAX)
        ));
    }
    let en = ftext(names.get("en"), "names.en", NAME_MAX, errs, true);
    let te = ftext(names.get("te"), "names.te", NAME_MAX, errs, false);
    let mut out = Vec::new();
    match names.get("aliases") {
        None | Some(Value::Null) => {}
        Some(Value::Array(al)) => {
            if al.len() > ALIASES_MAX {
                errs.push(format!("at most {ALIASES_MAX} aliases"));
            }
            let mut seen: Vec<String> = vec![
                en.as_deref().unwrap_or("").to_lowercase(),
                te.as_deref().unwrap_or("").to_lowercase(),
            ];
            for a in al.iter().take(ALIASES_MAX) {
                if let Some(s) = ftext(Some(a), "alias", ALIAS_MAX, errs, false) {
                    let l = s.to_lowercase();
                    if !seen.contains(&l) {
                        seen.push(l);
                        out.push(s);
                    }
                }
            }
        }
        Some(_) => errs.push("names.aliases must be a list".into()),
    }
    (en, te, out)
}

fn cross_check(n: &Map<String, Value>, errs: &mut Vec<String>) {
    let g = |k: &str| n.get(k).and_then(|v| v.as_f64());
    let parts: Vec<Option<f64>> = ["protein_g", "carbs_g", "fat_g", "water_g"]
        .iter()
        .map(|k| g(k))
        .collect();
    if parts.iter().all(|p| p.is_some())
        && parts.iter().fold(0.0, |a, p| a + p.unwrap_or(0.0)) > 105.0
    {
        errs.push("protein + carbs + fat + water exceeds 105 g per 100 g".into());
    }
    if let (Some(s), Some(c)) = (g("sugars_g"), g("carbs_g")) {
        if s > c + 0.5 {
            errs.push("sugars_g is more than carbs_g".into());
        }
    }
    if let (Some(f), Some(c)) = (g("fibre_g"), g("carbs_g")) {
        if f > c + 0.5 {
            errs.push("fibre_g is more than carbs_g (carbs include fibre)".into());
        }
    }
    let fats: Vec<Option<f64>> = ["sat_fat_g", "mono_fat_g", "poly_fat_g", "trans_fat_g"]
        .iter()
        .map(|k| g(k))
        .collect();
    if let Some(fat) = g("fat_g") {
        if fats[..3].iter().all(|f| f.is_some())
            && fats.iter().fold(0.0, |a, f| a + f.unwrap_or(0.0)) > fat * 1.1 + 0.5
        {
            errs.push("saturated + mono + poly + trans fat is more than fat_g".into());
        }
    }
}

/// food_rules `clean_nutrients`: the full list in order, null = unknown.
pub fn clean_nutrients(raw: Option<&Value>, errs: &mut Vec<String>) -> Map<String, Value> {
    let nl = nutrients();
    let all_null = || {
        nl.keys
            .iter()
            .map(|k| (k.clone(), Value::Null))
            .collect::<Map<String, Value>>()
    };
    let empty = Map::new();
    let raw = match raw {
        None | Some(Value::Null) => &empty,
        Some(Value::Object(m)) => m,
        Some(_) => {
            errs.push("nutrients must be an object".into());
            return all_null();
        }
    };
    let bad: Vec<&String> = raw
        .keys()
        .filter(|k| !nl.max.contains_key(k.as_str()))
        .collect();
    if !bad.is_empty() {
        errs.push(format!(
            "unknown nutrient key: {}",
            sorted_keys_joined(bad.into_iter(), 5)
        ));
    }
    let mut out = Map::new();
    for k in &nl.keys {
        let v = match raw.get(k) {
            None | Some(Value::Null) => Value::Null,
            Some(x) => match num_of(x) {
                None => {
                    errs.push(format!("nutrient {k} must be a number or null"));
                    Value::Null
                }
                Some(f) => {
                    let mx = nl.max[k];
                    if f.is_nan() || !(0.0..=mx).contains(&f) {
                        errs.push(format!("nutrient {k} must be between 0 and {}", fmt_g(mx)));
                        Value::Null
                    } else {
                        float_value(f)
                    }
                }
            },
        };
        out.insert(k.clone(), v);
    }
    cross_check(&out, errs);
    out
}

fn clean_factors(raw: Option<&Value>, errs: &mut Vec<String>) -> Map<String, Value> {
    let mut out = Map::new();
    let raw = match raw {
        None | Some(Value::Null) => return out,
        Some(Value::Object(m)) => m,
        Some(_) => {
            errs.push("factors must be an object".into());
            return out;
        }
    };
    for k in raw.keys() {
        if !["yield", "cooked_of", "oil_absorption"].contains(&k.as_str()) {
            errs.push(format!("unknown factors key: {k}"));
        }
    }
    if present(raw.get("yield")).is_some() {
        if let Some(v) = fnum(raw.get("yield"), "factors.yield", 0.1, 10.0, errs, false) {
            out.insert("yield".into(), float_value(v));
        }
    }
    if present(raw.get("cooked_of")).is_some() {
        if let Some(v) = fid(raw.get("cooked_of"), errs, "factors.cooked_of") {
            out.insert("cooked_of".into(), Value::String(v));
        }
    }
    match present(raw.get("oil_absorption")) {
        None => {}
        Some(Value::Object(oa)) => {
            let mut d = Map::new();
            for (m, v) in oa {
                if !METHODS.contains(&m.as_str()) || m == "raw" {
                    errs.push(format!("factors.oil_absorption: unknown method {m}"));
                    continue;
                }
                if let Some(x) = fnum(
                    Some(v),
                    &format!("factors.oil_absorption.{m}"),
                    0.0,
                    60.0,
                    errs,
                    false,
                ) {
                    d.insert(m.clone(), float_value(x));
                }
            }
            if !d.is_empty() {
                out.insert("oil_absorption".into(), Value::Object(d));
            }
        }
        Some(_) => errs.push(
            "factors.oil_absorption must be an object {method: grams of oil per 100 g raw}".into(),
        ),
    }
    out
}

fn clean_unit_weights(
    raw: Option<&Value>,
    errs: &mut Vec<String>,
    field: &str,
) -> Map<String, Value> {
    let mut out = Map::new();
    let raw = match raw {
        None | Some(Value::Null) => return out,
        Some(Value::Object(m)) => m,
        Some(_) => {
            errs.push(format!("{field} must be an object {{unit: grams}}"));
            return out;
        }
    };
    if raw.len() > UNIT_WEIGHTS_MAX {
        errs.push(format!("at most {UNIT_WEIGHTS_MAX} unit weights"));
    }
    for (u, v) in raw.iter().take(UNIT_WEIGHTS_MAX) {
        if !unit_ok(u) {
            let short: String = u.chars().take(30).collect();
            errs.push(format!(
                "{field}: bad unit name {} (lowercase letters, digits, space, - or _)",
                py_repr(&short)
            ));
            continue;
        }
        if let Some(x) = fnum(Some(v), &format!("{field}.{u}"), 0.1, 5000.0, errs, false) {
            out.insert(u.clone(), float_value(x));
        }
    }
    out
}

fn unknown_fields(body: &Map<String, Value>, known: &[&str], errs: &mut Vec<String>) {
    let extra: Vec<&String> = body
        .keys()
        .filter(|k| !known.contains(&k.as_str()))
        .collect();
    if !extra.is_empty() {
        errs.push(format!(
            "unknown field: {}",
            sorted_keys_joined(extra.into_iter(), 5)
        ));
    }
}

fn names_value(en: Option<String>, te: Option<String>, aliases: Vec<String>) -> Value {
    let mut m = Map::new();
    m.insert("en".into(), opt_str(en));
    m.insert("te".into(), opt_str(te));
    m.insert(
        "aliases".into(),
        Value::Array(aliases.into_iter().map(Value::String).collect()),
    );
    Value::Object(m)
}

/// food_rules `clean_ingredient`: Err = every problem found.
pub fn clean_ingredient(body: &Value) -> Result<Map<String, Value>, Vec<String>> {
    let Some(b) = body.as_object() else {
        return Err(vec!["each ingredient must be an object".into()]);
    };
    let mut errs = Vec::new();
    let iid = fid(b.get("id"), &mut errs, "id");
    let (en, te, aliases) = names(b, &mut errs);
    let group = b.get("group");
    if !str_in(group, &GROUPS) {
        errs.push(format!("group must be one of: {}", GROUPS.join(", ")));
    }
    let state = b
        .get("state")
        .cloned()
        .unwrap_or_else(|| Value::String("raw".into()));
    if !str_in(Some(&state), &ING_STATES) {
        errs.push(format!("state must be one of: {}", ING_STATES.join(", ")));
    }
    let nutrients = clean_nutrients(b.get("nutrients"), &mut errs);
    let mut edible = None;
    if present(b.get("edible_pct")).is_some() {
        edible = fnum(
            b.get("edible_pct"),
            "edible_pct",
            0.0,
            100.0,
            &mut errs,
            true,
        );
    }
    let factors = clean_factors(b.get("factors"), &mut errs);
    if let (Some(co), Some(id)) = (
        factors.get("cooked_of").and_then(|v| v.as_str()),
        iid.as_deref(),
    ) {
        if co == id {
            errs.push("factors.cooked_of cannot point to itself".into());
        }
    }
    let units = clean_unit_weights(b.get("unit_weights"), &mut errs, "unit_weights");
    let source = ftext(b.get("source"), "source", SOURCE_MAX, &mut errs, true);
    let source_ref = ftext(
        b.get("source_ref"),
        "source_ref",
        SOURCE_REF_MAX,
        &mut errs,
        false,
    );
    let conf = b.get("confidence");
    if !str_in(conf, &CONFIDENCE) {
        errs.push(format!(
            "confidence is required: one of {}",
            CONFIDENCE.join(", ")
        ));
    }
    unknown_fields(
        b,
        &[
            "id",
            "names",
            "group",
            "state",
            "nutrients",
            "edible_pct",
            "factors",
            "unit_weights",
            "source",
            "source_ref",
            "confidence",
            "version",
            "updated_at",
            "deleted",
        ],
        &mut errs,
    );
    if !errs.is_empty() {
        return Err(errs);
    }
    let mut m = Map::new();
    m.insert("id".into(), opt_str(iid));
    m.insert("names".into(), names_value(en, te, aliases));
    m.insert("group".into(), group.cloned().unwrap_or(Value::Null));
    m.insert("state".into(), state);
    m.insert("nutrients".into(), Value::Object(nutrients));
    m.insert("edible_pct".into(), opt_f(edible));
    m.insert("factors".into(), Value::Object(factors));
    m.insert("unit_weights".into(), Value::Object(units));
    m.insert("source".into(), opt_str(source));
    m.insert("source_ref".into(), opt_str(source_ref));
    m.insert("confidence".into(), conf.cloned().unwrap_or(Value::Null));
    Ok(m)
}

/// food_rules `clean_dish`. `known` answers "does this live ingredient exist" (None = not checked).
pub fn clean_dish(
    body: &Value,
    known: Option<&mut dyn FnMut(&str) -> bool>,
) -> Result<Map<String, Value>, Vec<String>> {
    let Some(b) = body.as_object() else {
        return Err(vec!["each dish must be an object".into()]);
    };
    let mut known = known;
    let mut errs = Vec::new();
    let did = fid(b.get("id"), &mut errs, "id");
    let (en, te, aliases) = names(b, &mut errs);
    let cat = b.get("category");
    if !str_in(cat, &DISH_CATEGORIES) {
        errs.push(format!(
            "category must be one of: {}",
            DISH_CATEGORIES.join(", ")
        ));
    }
    let dm = dish_methods();
    let method = b
        .get("method")
        .cloned()
        .unwrap_or_else(|| Value::String("mixed".into()));
    if !str_in(Some(&method), &dm) {
        errs.push(format!("method must be one of: {}", dm.join(", ")));
    }
    let mut ings: Vec<Value> = Vec::new();
    match b.get("ingredients") {
        Some(Value::Array(list)) if !list.is_empty() => {
            if list.len() > DISH_INGREDIENTS_MAX {
                errs.push(format!(
                    "at most {DISH_INGREDIENTS_MAX} ingredients per dish"
                ));
            }
            for (i, it) in list.iter().take(DISH_INGREDIENTS_MAX).enumerate() {
                let Some(it) = it.as_object() else {
                    errs.push(format!("ingredients[{i}] must be an object"));
                    continue;
                };
                let mut sub = Vec::new();
                let iid = fid(
                    it.get("ingredientId"),
                    &mut sub,
                    &format!("ingredients[{i}].ingredientId"),
                );
                let g = fnum(
                    it.get("rawG"),
                    &format!("ingredients[{i}].rawG"),
                    0.0,
                    20000.0,
                    &mut sub,
                    true,
                );
                let m = present(it.get("method"));
                if m.is_some() && !str_in(m, &METHODS) {
                    sub.push(format!(
                        "ingredients[{i}].method must be one of: {}",
                        METHODS.join(", ")
                    ));
                }
                if it
                    .keys()
                    .any(|k| !["ingredientId", "rawG", "method"].contains(&k.as_str()))
                {
                    sub.push(format!("ingredients[{i}] has unknown keys"));
                }
                if let (Some(id), Some(f)) = (iid.as_deref(), known.as_mut()) {
                    if !f(id) {
                        sub.push(format!("ingredients[{i}]: unknown ingredient {id}"));
                    }
                }
                let ok = sub.is_empty();
                errs.extend(sub);
                if ok {
                    let mut o = Map::new();
                    o.insert("ingredientId".into(), opt_str(iid));
                    o.insert("rawG".into(), opt_f(g));
                    if truthy(m) {
                        o.insert("method".into(), m.cloned().unwrap_or(Value::Null));
                    }
                    ings.push(Value::Object(o));
                }
            }
        }
        _ => errs.push("ingredients must be a non-empty list of {ingredientId, rawG}".into()),
    }
    let mut portion = Value::Null;
    if let Some(p) = present(b.get("portion")) {
        match p.as_object() {
            Some(pm)
                if pm
                    .keys()
                    .all(|k| ["unit", "grams", "label_en", "label_te"].contains(&k.as_str())) =>
            {
                let unit = pm.get("unit");
                if !unit.and_then(|u| u.as_str()).map(unit_ok).unwrap_or(false) {
                    errs.push(
                        "portion.unit must be lowercase text such as piece, katori, plate".into(),
                    );
                }
                let g = fnum(
                    pm.get("grams"),
                    "portion.grams",
                    0.1,
                    5000.0,
                    &mut errs,
                    false,
                );
                let le = ftext(
                    pm.get("label_en"),
                    "portion.label_en",
                    NAME_MAX,
                    &mut errs,
                    false,
                );
                let lt = ftext(
                    pm.get("label_te"),
                    "portion.label_te",
                    NAME_MAX,
                    &mut errs,
                    false,
                );
                let mut o = Map::new();
                o.insert("unit".into(), unit.cloned().unwrap_or(Value::Null));
                o.insert("grams".into(), opt_f(g));
                if let Some(le) = le {
                    o.insert("label_en".into(), Value::String(le));
                }
                if let Some(lt) = lt {
                    o.insert("label_te".into(), Value::String(lt));
                }
                portion = Value::Object(o);
            }
            _ => errs.push("portion must be an object {unit, grams, label_en?, label_te?}".into()),
        }
    }
    let mut cooked = None;
    if present(b.get("cooked_weight_g")).is_some() {
        cooked = fnum(
            b.get("cooked_weight_g"),
            "cooked_weight_g",
            0.0,
            50000.0,
            &mut errs,
            true,
        );
    }
    let source = ftext(b.get("source"), "source", SOURCE_MAX, &mut errs, true);
    let notes = ftext(b.get("notes"), "notes", NOTES_MAX, &mut errs, false);
    unknown_fields(
        b,
        &[
            "id",
            "names",
            "category",
            "ingredients",
            "method",
            "portion",
            "cooked_weight_g",
            "source",
            "notes",
            "version",
            "updated_at",
            "deleted",
        ],
        &mut errs,
    );
    if !errs.is_empty() {
        return Err(errs);
    }
    let mut m = Map::new();
    m.insert("id".into(), opt_str(did));
    m.insert("names".into(), names_value(en, te, aliases));
    m.insert("category".into(), cat.cloned().unwrap_or(Value::Null));
    m.insert("ingredients".into(), Value::Array(ings));
    m.insert("method".into(), method);
    m.insert("portion".into(), portion);
    m.insert("cooked_weight_g".into(), opt_f(cooked));
    m.insert("source".into(), opt_str(source));
    m.insert("notes".into(), opt_str(notes));
    Ok(m)
}

/// food_rules `_content`: the public shape without version/updated_at/deleted.
pub fn content(public: &Map<String, Value>) -> Map<String, Value> {
    public
        .iter()
        .filter(|(k, _)| !matches!(k.as_str(), "version" | "updated_at" | "deleted"))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect()
}

/// food_rules `merge_ingredient` (`merge_nutrients` = true) / `merge_dish` (false): partial edit of the public shape.
pub fn merge(
    existing_public: &Map<String, Value>,
    patch: &Map<String, Value>,
    merge_nutrients: bool,
) -> Map<String, Value> {
    let mut base = content(existing_public);
    for (k, v) in patch {
        let mergeable = (k == "nutrients" && merge_nutrients) || k == "names";
        if mergeable && v.is_object() {
            let mut m = base
                .get(k)
                .and_then(|x| x.as_object())
                .cloned()
                .unwrap_or_default();
            for (a, b) in v.as_object().into_iter().flatten() {
                m.insert(a.clone(), b.clone());
            }
            base.insert(k.clone(), Value::Object(m));
        } else if matches!(k.as_str(), "id" | "version" | "updated_at" | "deleted") {
            continue;
        } else {
            base.insert(k.clone(), v.clone());
        }
    }
    base
}

// =========================================================================================== food review
pub const REVIEW_FIELDS: [&str; 2] = ["name_te", "fact"];
const VERDICTS: [&str; 3] = ["correct", "wrong", "unsure"];
const MAX_SUGGESTION: usize = 120;
const MAX_NOTE: usize = 300;

/// Python `re.match("^[class]{lo,hi}$", s)`: `$` also matches before ONE trailing newline.
fn dollar_match(s: &str, lo: usize, hi: usize, class: impl Fn(u8) -> bool) -> bool {
    let t = s.strip_suffix('\n').unwrap_or(s);
    (lo..=hi).contains(&t.len()) && t.bytes().all(class)
}

fn review_ctrl(c: char) -> bool {
    let u = c as u32;
    u <= 0x1f || u == 0x7f || u == 0x200e || u == 0x200f || (0x202a..=0x202e).contains(&u)
}

/// food_review `clean_text`: None = refused (HTML).
pub fn review_text(x: Option<&str>, limit: usize) -> Option<String> {
    let Some(x) = x else {
        return Some(String::new());
    };
    let s: String = x.chars().filter(|c| !review_ctrl(*c)).collect();
    let s = py_strip(&s);
    if s.contains('<') || s.contains('>') {
        return None;
    }
    Some(s.chars().take(limit).collect())
}

/// One answer of `POST /api/food/review` (typed like the pydantic model).
#[derive(Debug, Clone, serde::Deserialize)]
pub struct Answer {
    pub client_id: String,
    pub item_id: String,
    pub field: String,
    pub verdict: String,
    #[serde(default)]
    pub suggestion: Option<String>,
    #[serde(default)]
    pub note: Option<String>,
    #[serde(default)]
    pub at: Option<String>,
}

/// A stored answer row.
#[derive(Debug, Clone, PartialEq)]
pub struct ReviewRow {
    pub client_id: String,
    pub item_id: String,
    pub field: String,
    pub verdict: String,
    pub suggestion: String,
    pub note: String,
    pub at: String,
}

/// food_review `validate`: the row, or the error text.
pub fn validate_answer(a: &Answer) -> Result<ReviewRow, String> {
    if !dollar_match(&a.client_id, 8, 128, |b| {
        b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
    }) {
        return Err("client_id must be 8-128 characters of A-Z a-z 0-9 _ -".into());
    }
    if !dollar_match(&a.item_id, 1, 64, |b| {
        b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_'
    }) {
        return Err("item_id must be 1-64 characters of a-z 0-9 _".into());
    }
    if !REVIEW_FIELDS.contains(&a.field.as_str()) {
        return Err(format!(
            "field must be one of: {}",
            REVIEW_FIELDS.join(", ")
        ));
    }
    if !VERDICTS.contains(&a.verdict.as_str()) {
        return Err(format!("verdict must be one of: {}", VERDICTS.join(", ")));
    }
    let sug = review_text(a.suggestion.as_deref(), MAX_SUGGESTION);
    let note = review_text(a.note.as_deref(), MAX_NOTE);
    let (Some(mut sug), Some(note)) = (sug, note) else {
        return Err("suggestion and note must be plain text (no HTML)".into());
    };
    let Some(at) = review_text(a.at.as_deref(), 40) else {
        return Err("at must be a timestamp".into());
    };
    if a.verdict != "wrong" {
        sug = String::new();
    }
    Ok(ReviewRow {
        client_id: a.client_id.clone(),
        item_id: a.item_id.clone(),
        field: a.field.clone(),
        verdict: a.verdict.clone(),
        suggestion: sug,
        note,
        at,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn nutrient_list_loads() {
        let n = nutrients();
        assert_eq!(n.keys.len(), 35);
        assert!(n.max.contains_key("energy_kcal"));
    }

    #[test]
    fn product_basics() {
        let p = clean_product(
            &json!({"name": " Biscuit\u{1} ", "nutrients": {"kcal": 450}}),
            false,
            false,
        )
        .unwrap();
        assert_eq!(p["name"], json!("Biscuit"));
        assert_eq!(p["kcal_100g"], json!(450.0));
        assert_eq!(p["source"], json!("user"));
        assert_eq!(
            clean_product(&json!({"nutrients": {"kcal": 5000}}), false, false).unwrap_err(),
            "kcal must be between 0 and 900"
        );
        assert_eq!(
            clean_product(&json!({"serving_size_g": true}), false, false).unwrap_err(),
            "serving_size_g must be a number"
        );
    }

    #[test]
    fn review_dollar() {
        assert!(dollar_match("abcdefgh\n", 8, 128, |b| b.is_ascii_alphanumeric()));
        assert!(!dollar_match("abcdefgh\n\n", 8, 128, |b| b.is_ascii_alphanumeric()));
    }
}
