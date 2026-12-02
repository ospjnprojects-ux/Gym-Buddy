//! Lenient check-in cleaning for `/admin/checkins` (mcp_tools.py `clean_checkin`, `checkin_nonempty`,
//! `clean_media_refs`) and workout status counting (`session_counts`).
use gb_core::prelude::*;

/// Python `float(x)` for JSON values (bools excluded): numbers and numeric strings.
fn py_float(x: &Value) -> Option<f64> {
    match x {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => {
            let t = s.trim().replace('_', "");
            match t.to_ascii_lowercase().as_str() {
                "inf" | "+inf" | "infinity" | "+infinity" => Some(f64::INFINITY),
                "-inf" | "-infinity" => Some(f64::NEG_INFINITY),
                "nan" | "+nan" | "-nan" => Some(f64::NAN),
                _ => t.parse::<f64>().ok(),
            }
        }
        _ => None,
    }
}

/// `_fin`: any finite number or None.
fn fin(x: Option<&Value>) -> Option<f64> {
    py_float(x?).filter(|v| v.is_finite())
}

/// `_w`: finite, non-negative number or None.
fn w(x: Option<&Value>) -> Option<f64> {
    fin(x).filter(|v| *v >= 0.0)
}

/// Python `str(x)` of a JSON scalar.
fn py_str(x: &Value) -> String {
    match x {
        Value::String(s) => s.clone(),
        Value::Bool(true) => "True".into(),
        Value::Bool(false) => "False".into(),
        Value::Number(n) => match n.as_f64() {
            Some(f) if !n.is_i64() && !n.is_u64() => pyjson::float_repr(f),
            _ => n.to_string(),
        },
        _ => String::new(),
    }
}

/// `_s`: None/dict/list -> "", else str(x)[:limit].
fn s(x: Option<&Value>, limit: usize) -> String {
    match x {
        None | Some(Value::Null) | Some(Value::Object(_)) | Some(Value::Array(_)) => String::new(),
        Some(v) => py_str(v).chars().take(limit).collect(),
    }
}

/// `_ts`: canonical timestamp or None.
fn ts(x: Option<&Value>) -> Option<String> {
    match x {
        Some(Value::String(v)) if !v.trim().is_empty() => norm_ts(v.trim()),
        _ => None,
    }
}

fn media_id_ok(id: &str) -> bool {
    let b = id.as_bytes();
    (8..=64).contains(&b.len())
        && b[0].is_ascii_hexdigit()
        && b[1..].iter().all(|c| c.is_ascii_hexdigit() || *c == b'-')
}

fn clean_media_refs(raw: Option<&Value>, kind: &str) -> Vec<Value> {
    let mut out = Vec::new();
    if let Some(Value::Array(a)) = raw {
        for r in a {
            let Some(o) = r.as_object() else { continue };
            let Some(id) = o
                .get("id")
                .and_then(|x| x.as_str())
                .filter(|i| media_id_ok(i))
            else {
                continue;
            };
            let b = w(o.get("bytes"));
            let d = w(o.get("duration_s"));
            let created = ts(o.get("created_at")).unwrap_or_else(|| s(o.get("created_at"), 40));
            out.push(
                json!({"id": id.to_lowercase(), "kind": kind, "mime": s(o.get("mime"), 100),
                            "bytes": b.map(|v| v.trunc() as i64).unwrap_or(0),
                            "duration_s": d.map(|v| v.trunc() as i64), "created_at": created}),
            );
            if out.len() >= 100 {
                break;
            }
        }
    }
    out
}

/// `clean_checkin`: None when absent or not an object.
pub fn clean_checkin(raw: Option<&Value>) -> Option<Map<String, Value>> {
    let o = raw?.as_object()?;
    let wt = fin(o.get("body_weight_kg")).filter(|v| *v > 0.0 && *v <= 700.0);
    let at = ts(o.get("at")).unwrap_or_else(|| s(o.get("at"), 40));
    let mut m = Map::new();
    m.insert(
        "body_weight_kg".into(),
        wt.map(pyjson::float_value).unwrap_or(Value::Null),
    );
    m.insert("note".into(), json!(s(o.get("note"), 5000)));
    m.insert(
        "photos".into(),
        json!(clean_media_refs(o.get("photos"), "photo")),
    );
    m.insert(
        "voice".into(),
        json!(clean_media_refs(o.get("voice"), "voice")),
    );
    m.insert(
        "videos".into(),
        json!(clean_media_refs(o.get("videos"), "video")),
    );
    m.insert(
        "at".into(),
        if at.is_empty() {
            Value::Null
        } else {
            json!(at)
        },
    );
    Some(m)
}

pub fn checkin_nonempty(ci: &Map<String, Value>) -> bool {
    let nonempty_list = |k: &str| {
        ci.get(k)
            .and_then(|x| x.as_array())
            .map(|a| !a.is_empty())
            .unwrap_or(false)
    };
    !ci.get("body_weight_kg")
        .map(|x| x.is_null())
        .unwrap_or(true)
        || !ci
            .get("note")
            .and_then(|x| x.as_str())
            .unwrap_or("")
            .trim()
            .is_empty()
        || nonempty_list("photos")
        || nonempty_list("voice")
        || nonempty_list("videos")
}

/// `derive_status`: stored status if valid, else end_at -> done, start_at -> running, else planned.
pub fn derive_status(
    status: Option<&str>,
    start_at: Option<&str>,
    end_at: Option<&str>,
) -> &'static str {
    match status {
        Some("planned") => return "planned",
        Some("running") => return "running",
        Some("done") => return "done",
        _ => {}
    }
    if end_at.map(|x| !x.is_empty()).unwrap_or(false) {
        "done"
    } else if start_at.map(|x| !x.is_empty()).unwrap_or(false) {
        "running"
    } else {
        "planned"
    }
}

/// `session_counts`: (sessions, planned, running, done); sessions = running + done.
pub fn session_counts(
    c: &rusqlite::Connection,
    uid: &str,
) -> rusqlite::Result<(i64, i64, i64, i64)> {
    let mut st = c.prepare_cached(
        "SELECT status, start_at, end_at FROM workouts WHERE user_id=? AND deleted=0",
    )?;
    let mut rows = st.query([uid])?;
    let (mut p, mut r, mut d) = (0, 0, 0);
    while let Some(row) = rows.next()? {
        let status: Option<String> = row.get(0)?;
        let start: Option<String> = row.get(1)?;
        let end: Option<String> = row.get(2)?;
        match derive_status(status.as_deref(), start.as_deref(), end.as_deref()) {
            "planned" => p += 1,
            "running" => r += 1,
            _ => d += 1,
        }
    }
    Ok((r + d, p, r, d))
}
