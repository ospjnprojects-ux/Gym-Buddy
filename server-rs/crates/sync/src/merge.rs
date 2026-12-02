//! Merge (`upsert`, LWW on the canonical updated_at strings), read-back (`changed`), row shapes (`row_to_*`) and the
//! GET list queries: main.py `sync()` and the list routes, 1:1.
use crate::clean::{self as c, fin};
use crate::model::{Item, SyncReq};
use crate::py::{self, get, Obj};
use gb_core::error::ApiResult;
use gb_core::pyjson;
use rusqlite::types::{Value as Sql, ValueRef};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Map, Value};

/// Response key order of the sync answer.
pub const RESPONSE_ORDER: [&str; 9] = [
    "notes",
    "workouts",
    "routines",
    "gyms",
    "feedback",
    "food",
    "day_marks",
    "machines",
    "exercise_defs",
];

/// main.py `norm_ts(s)` for a str: None when empty or unparsable.
pub fn norm(s: &str) -> Option<String> {
    if s.is_empty() {
        return None;
    }
    gb_core::time::norm_ts(py::strip(s))
}

/// `norm_ts(x)` for an `Any` value: `str(x)` is parsed (an int like 20260301 is a basic-format date).
fn norm_any(x: &Value) -> Option<String> {
    if !py::truthy(x) {
        return None;
    }
    norm(&py::to_str(x))
}

/// A Python value bound as an SQLite parameter.
fn sql(v: &Value) -> Sql {
    match v {
        Value::Null => Sql::Null,
        Value::Bool(b) => Sql::Integer(*b as i64),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                Sql::Integer(i)
            } else if let Some(f) = n.as_f64() {
                Sql::Real(f)
            } else {
                Sql::Null
            }
        }
        Value::String(s) => Sql::Text(s.clone()),
        other => Sql::Text(pyjson::dumps(other)),
    }
}

fn text(s: impl Into<String>) -> Sql {
    Sql::Text(s.into())
}

fn opt_real(v: Option<f64>) -> Sql {
    v.map(Sql::Real).unwrap_or(Sql::Null)
}

type Fields = Vec<(&'static str, Sql)>;

/// Last-write-wins upsert. 1 when written, 0 when skipped (unparsable updated_at, or older than the stored row).
#[allow(clippy::too_many_arguments)]
fn upsert(
    tx: &Connection,
    table: &str,
    key: &str,
    uid: &str,
    kv: &str,
    item: &Item,
    dev: &str,
    srv_now: &str,
    fields: Fields,
) -> ApiResult<i64> {
    let Some(ts) = norm(item.s("updated_at")) else {
        return Ok(0);
    };
    let stored: Option<Sql> = tx
        .prepare_cached(&format!(
            "SELECT updated_at FROM {table} WHERE user_id=? AND {key}=?"
        ))?
        .query_row(rusqlite::params![uid, kv], |r| r.get::<_, Sql>(0))
        .optional()?;
    if let Some(Sql::Text(old)) = &stored {
        if ts.as_str() < old.as_str() {
            return Ok(0);
        }
    }
    let mut cols: Vec<&str> = vec!["user_id", key];
    let mut vals: Vec<Sql> = vec![text(uid), text(kv)];
    for (k, v) in fields {
        cols.push(k);
        vals.push(v);
    }
    cols.extend(["updated_at", "deleted", "device_id", "server_modified"]);
    vals.extend([
        text(ts),
        Sql::Integer(item.deleted as i64),
        text(dev),
        text(srv_now),
    ]);
    let sets: Vec<String> = cols
        .iter()
        .filter(|k| **k != "user_id" && **k != key)
        .map(|k| format!("{k}=excluded.{k}"))
        .collect();
    let sqls = format!(
        "INSERT INTO {table}({}) VALUES({}) ON CONFLICT(user_id,{key}) DO UPDATE SET {}",
        cols.join(","),
        vec!["?"; cols.len()].join(","),
        sets.join(",")
    );
    tx.prepare_cached(&sqls)?
        .execute(rusqlite::params_from_iter(vals.iter()))?;
    Ok(1)
}

fn workout_fields(w: &Item) -> Fields {
    let start_raw = w.get("start_at");
    let start = match start_raw.as_str().and_then(norm) {
        Some(s) => Value::String(s),
        None => match start_raw {
            Value::String(s) if !s.is_empty() => start_raw.clone(),
            _ => Value::Null,
        },
    };
    let end = match w.get("end_at").as_str().and_then(norm) {
        Some(s) => Value::String(s),
        None => Value::Null,
    };
    let status = c::derive_status(w.get("status"), &start, &end);
    let exercises = w
        .get("exercises")
        .as_array()
        .map(|a| c::clean_exercises(a))
        .unwrap_or_else(|| "[]".into());
    vec![
        ("name", text(w.s("name"))),
        ("routine_id", sql(w.get("routine_id"))),
        ("date", sql(w.get("date"))),
        ("day", sql(w.get("day"))),
        ("start_at", sql(&start)),
        ("end_at", sql(&end)),
        ("status", text(status)),
        ("start_lat", opt_real(w.num("start_lat"))),
        ("start_lon", opt_real(w.num("start_lon"))),
        ("end_lat", opt_real(w.num("end_lat"))),
        ("end_lon", opt_real(w.num("end_lon"))),
        (
            "estimated_min",
            c::est_min(w.get("estimated_min"))
                .map(Sql::Integer)
                .unwrap_or(Sql::Null),
        ),
        ("gym_id", sql(&c::str_or_none(w.get("gym_id")))),
        ("gym_name", sql(&c::str_or_none(w.get("gym_name")))),
        ("gym_lat", opt_real(c::coord(w.get("gym_lat"), 90.0))),
        ("gym_lon", opt_real(c::coord(w.get("gym_lon"), 180.0))),
        ("at_gym", Sql::Integer(c::bool_(w.get("at_gym")) as i64)),
        ("manual", Sql::Integer(c::bool_(w.get("manual")) as i64)),
        (
            "extra",
            text(pyjson::dumps(&Value::Object(c::clean_extra(&w.extra)))),
        ),
        (
            "description",
            text(c::clean_description(w.get("description"), c::DESC_MAX)),
        ),
        ("color", sql(&c::clean_color(w.get("color")))),
        ("icon", sql(&c::clean_icon(w.get("icon")))),
        ("exercises", text(exercises)),
    ]
}

fn routine_fields(r: &Item) -> Fields {
    let exercises = r
        .get("exercises")
        .as_array()
        .map(|a| c::clean_exercises(a))
        .unwrap_or_else(|| "[]".into());
    vec![
        ("name", text(r.s("name"))),
        ("exercises", text(exercises)),
        (
            "description",
            text(c::clean_description(r.get("description"), c::DESC_MAX)),
        ),
        ("color", sql(&c::clean_color(r.get("color")))),
        ("icon", sql(&c::clean_icon(r.get("icon")))),
        (
            "extra",
            text(pyjson::dumps(&Value::Object(c::clean_routine_extra(
                &r.extra,
            )))),
        ),
    ]
}

fn gym_fields(g: &Item) -> Fields {
    let rad = fin(g.get("radius_m"));
    let radius = match rad {
        Some(r) if 0.0 < r && r <= 1_000_000.0 => py::int_of(r),
        _ => 150,
    };
    vec![
        ("name", text(g.s("name"))),
        ("lat", opt_real(c::coord(g.get("lat"), 90.0))),
        ("lon", opt_real(c::coord(g.get("lon"), 180.0))),
        ("radius_m", Sql::Integer(radius)),
        ("kind", text(c::clean_loc_kind(g.get("kind")))),
    ]
}

fn feedback_fields(fb: &Item) -> Fields {
    let kind = fb.get("kind");
    let screen = c::s_(fb.get("screen"), 100);
    let created = norm_any(fb.get("created_at")).or_else(|| norm(fb.s("updated_at")));
    vec![
        (
            "kind",
            if c::is_in(kind, &c::FEEDBACK_KINDS) {
                sql(kind)
            } else {
                text("other")
            },
        ),
        ("message", text(c::s_(fb.get("message"), 20000))),
        (
            "voice",
            text(pyjson::dumps(&Value::Array(c::clean_media_refs(
                fb.get("voice"),
                "voice",
            )))),
        ),
        ("app_version", text(c::s_(fb.get("app_version"), 40))),
        (
            "screen",
            if screen.is_empty() {
                Sql::Null
            } else {
                text(screen)
            },
        ),
        ("created_at", created.map(text).unwrap_or(Sql::Null)),
    ]
}

fn food_fields(fd: &Item) -> Fields {
    let mut f: Fields = c::clean_food(&fd.f, fd.s("updated_at"))
        .into_iter()
        .map(|(k, v)| (k, sql(&v)))
        .collect();
    f.push(("extra", text(c::clean_food_extra(&fd.extra))));
    f
}

fn day_mark_fields(dm: &Item) -> Fields {
    vec![
        ("kind", text(c::clean_mark_kind(dm.get("kind")))),
        (
            "reason",
            text(py::strip(&c::s_(dm.get("reason"), c::MARK_REASON_MAX))),
        ),
        (
            "note",
            text(py::strip(&c::s_(dm.get("note"), c::MARK_NOTE_MAX))),
        ),
    ]
}

fn machine_fields(m: &Item) -> Fields {
    let kind = m.get("kind");
    let cardio = m.get("cardio");
    vec![
        ("name", text(py::strip(&c::s_(m.get("name"), 200)))),
        (
            "kind",
            if c::is_in(kind, &c::MACHINE_KINDS) {
                sql(kind)
            } else {
                text("none")
            },
        ),
        ("location_id", sql(&c::id_or_none(m.get("location_id")))),
        (
            "description",
            text(c::s_(m.get("description"), c::DESC_MAX)),
        ),
        (
            "muscles",
            text(pyjson::dumps(&Value::Array(c::clean_muscles(
                m.get("muscles"),
            )))),
        ),
        ("icon", sql(&c::clean_icon(m.get("icon")))),
        (
            "weight",
            text(pyjson::dumps(&Value::Object(c::clean_weight_rules(
                m.get("weight"),
            )))),
        ),
        (
            "cardio",
            match c::clean_cardio_rules(cardio) {
                Some(o) => text(pyjson::dumps(&Value::Object(o))),
                None => Sql::Null,
            },
        ),
        ("settings_note", text(c::s_(m.get("settings_note"), 2000))),
        ("extra", text(c::extra_json(&m.extra))),
    ]
}

fn exercise_def_fields(d: &Item) -> Fields {
    let t = d.get("type");
    vec![
        ("name", text(py::strip(&c::s_(d.get("name"), 200)))),
        (
            "type",
            if c::is_in(t, &c::EXDEF_TYPES) {
                sql(t)
            } else {
                text("strength")
            },
        ),
        ("machine_id", sql(&c::id_or_none(d.get("machine_id")))),
        (
            "muscles",
            text(pyjson::dumps(&Value::Array(c::clean_muscles(
                d.get("muscles"),
            )))),
        ),
        (
            "description",
            text(c::s_(d.get("description"), c::EX_DESC_MAX)),
        ),
        (
            "aliases",
            text(pyjson::dumps(&Value::Array(c::clean_aliases(
                d.get("aliases"),
            )))),
        ),
        ("extra", text(c::extra_json(&d.extra))),
    ]
}

/// Merge every item of `req` for `uid` (inside the caller's write transaction). Returns `accepted`.
pub fn merge(tx: &Connection, uid: &str, req: &SyncReq, srv_now: &str) -> ApiResult<i64> {
    let dev = req.device_id.as_str();
    let mut accepted = 0;
    for (table, items) in &req.tables {
        for it in items {
            let (key, fields) = match *table {
                "notes" => (
                    "id",
                    vec![("title", text(it.s("title"))), ("body", text(it.s("body")))],
                ),
                "workouts" => ("id", workout_fields(it)),
                "routines" => ("id", routine_fields(it)),
                "gyms" => ("id", gym_fields(it)),
                "feedback" => ("id", feedback_fields(it)),
                "food" => ("id", food_fields(it)),
                "day_marks" => {
                    if !c::valid_date(it.get("date")) {
                        continue; // a mark needs a real calendar date
                    }
                    ("date", day_mark_fields(it))
                }
                "machines" => ("id", machine_fields(it)),
                _ => ("id", exercise_def_fields(it)),
            };
            accepted += upsert(tx, table, key, uid, it.s(key), it, dev, srv_now, fields)?;
        }
    }
    Ok(accepted)
}

/// The whole sync answer (merge + read-back), minus `app`. Python: `sync()`.
pub fn sync_answer(
    tx: &Connection,
    uid: &str,
    req: &SyncReq,
    srv_now: &str,
    app: Value,
) -> ApiResult<Map<String, Value>> {
    let accepted = merge(tx, uid, req, srv_now)?;
    let since = req.since.as_deref().and_then(norm);
    let mut out = Map::new();
    out.insert("accepted".into(), json!(accepted));
    out.insert("server_time".into(), json!(srv_now));
    out.insert("app".into(), app);
    for t in RESPONSE_ORDER {
        let rows = changed(tx, t, uid, since.as_deref())?;
        out.insert(
            t.into(),
            Value::Array(rows.iter().map(|r| row_to(t, r)).collect()),
        );
    }
    Ok(out)
}

// ------------------------------------------------------------------------------------------------ reads
/// A column value as Python's sqlite3 returns it (as JSON; a non-finite REAL becomes null).
fn col(v: ValueRef<'_>) -> Value {
    match v {
        ValueRef::Null | ValueRef::Blob(_) => Value::Null,
        ValueRef::Integer(i) => Value::from(i),
        ValueRef::Real(f) => pyjson::float_value(f),
        ValueRef::Text(t) => Value::String(String::from_utf8_lossy(t).into_owned()),
    }
}

/// Rows of a query as ordered column maps.
pub fn query_rows(
    cn: &Connection,
    sql_: &str,
    args: &[&dyn rusqlite::ToSql],
) -> ApiResult<Vec<Obj>> {
    let mut st = cn.prepare_cached(sql_)?;
    let names: Vec<String> = st.column_names().into_iter().map(String::from).collect();
    let rows = st.query_map(args, |r| {
        let mut m = Map::new();
        for (i, n) in names.iter().enumerate() {
            m.insert(n.clone(), col(r.get_ref(i)?));
        }
        Ok(m)
    })?;
    Ok(rows.collect::<Result<Vec<_>, _>>()?)
}

/// `changed(c, table, uid, since)`
pub fn changed(
    cn: &Connection,
    table: &str,
    uid: &str,
    since: Option<&str>,
) -> ApiResult<Vec<Obj>> {
    match since {
        Some(s) if !s.is_empty() => query_rows(
            cn,
            &format!(
                "SELECT * FROM {table} WHERE user_id=? AND (updated_at > ? OR server_modified > ?) ORDER BY updated_at"
            ),
            &[&uid, &s, &s],
        ),
        _ => query_rows(cn, &format!("SELECT * FROM {table} WHERE user_id=? ORDER BY updated_at"), &[&uid]),
    }
}

fn r<'a>(row: &'a Obj, k: &str) -> &'a Value {
    get(row, k)
}

fn b(row: &Obj, k: &str) -> Value {
    Value::Bool(py::truthy(r(row, k)))
}

/// `json.loads(raw) if raw else default` (ValueError -> default).
fn jl(raw: &Value, default: Value) -> Value {
    match raw {
        Value::String(s) if !s.is_empty() => serde_json::from_str(s).unwrap_or(default),
        _ => default,
    }
}

/// `_extra_of(r)`: the extra column as a dict ({} when missing/invalid/not a dict).
fn extra_of(row: &Obj) -> Obj {
    match jl(r(row, "extra"), json!({})) {
        Value::Object(o) => o,
        _ => Map::new(),
    }
}

fn pick(row: &Obj, keys: &[&str]) -> Obj {
    keys.iter()
        .map(|k| ((*k).to_string(), r(row, k).clone()))
        .collect()
}

fn setdefault_extra(d: &mut Obj, row: &Obj) {
    if let Value::Object(x) = jl(r(row, "extra"), json!({})) {
        for (k, v) in x {
            if !d.contains_key(&k) {
                d.insert(k, v);
            }
        }
    }
}

pub fn row_to_note(row: &Obj) -> Value {
    let mut d = pick(row, &["id", "title", "body", "updated_at"]);
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_workout(row: &Obj) -> Value {
    let mut d = pick(
        row,
        &[
            "id",
            "name",
            "routine_id",
            "date",
            "day",
            "start_at",
            "end_at",
            "start_lat",
            "start_lon",
            "end_lat",
            "end_lon",
            "updated_at",
        ],
    );
    d.insert(
        "status".into(),
        json!(c::derive_status(
            r(row, "status"),
            r(row, "start_at"),
            r(row, "end_at")
        )),
    );
    for k in ["estimated_min", "gym_id", "gym_name", "gym_lat", "gym_lon"] {
        d.insert(k.into(), r(row, k).clone());
    }
    d.insert("at_gym".into(), b(row, "at_gym"));
    d.insert("manual".into(), b(row, "manual"));
    setdefault_extra(&mut d, row);
    c::apply_kind_yoga(&mut d);
    let desc = r(row, "description");
    d.insert(
        "description".into(),
        if py::truthy(desc) {
            desc.clone()
        } else {
            json!("")
        },
    );
    d.insert("color".into(), r(row, "color").clone());
    d.insert("icon".into(), r(row, "icon").clone());
    d.insert(
        "exercises".into(),
        Value::Array(c::exercises_of(r(row, "exercises"))),
    );
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_routine(row: &Obj) -> Value {
    let mut d = pick(row, &["id", "name"]);
    let desc = r(row, "description");
    d.insert(
        "description".into(),
        if py::truthy(desc) {
            desc.clone()
        } else {
            json!("")
        },
    );
    d.insert("color".into(), r(row, "color").clone());
    d.insert("icon".into(), r(row, "icon").clone());
    setdefault_extra(&mut d, row);
    c::apply_kind_yoga(&mut d);
    d.insert(
        "exercises".into(),
        Value::Array(c::exercises_of(r(row, "exercises"))),
    );
    d.insert("updated_at".into(), r(row, "updated_at").clone());
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_gym(row: &Obj) -> Value {
    let mut d = pick(row, &["id", "name", "lat", "lon", "radius_m"]);
    d.insert("kind".into(), json!(c::clean_loc_kind(r(row, "kind"))));
    d.insert("updated_at".into(), r(row, "updated_at").clone());
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_feedback(row: &Obj) -> Value {
    let voice = match jl(r(row, "voice"), json!([])) {
        v @ Value::Array(_) => v,
        _ => json!([]),
    };
    let mut d = pick(row, &["id", "kind", "message"]);
    d.insert("voice".into(), voice);
    for k in ["app_version", "screen", "created_at", "updated_at"] {
        d.insert(k.into(), r(row, k).clone());
    }
    d.insert("deleted".into(), b(row, "deleted"));
    d.insert("status".into(), r(row, "status").clone());
    Value::Object(d)
}

pub fn row_to_food(row: &Obj) -> Value {
    let mut d = if row.contains_key("extra") {
        extra_of(row)
    } else {
        Map::new()
    };
    for k in [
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
    ] {
        d.insert(k.into(), r(row, k).clone());
    }
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_day_mark(row: &Obj) -> Value {
    let mut d = pick(row, &["date", "kind", "reason", "note", "updated_at"]);
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_machine(row: &Obj) -> Value {
    let mut d = extra_of(row);
    for k in ["id", "name", "kind", "location_id", "description"] {
        d.insert(k.into(), r(row, k).clone());
    }
    d.insert("muscles".into(), jl(r(row, "muscles"), json!([])));
    d.insert("icon".into(), r(row, "icon").clone());
    d.insert("weight".into(), jl(r(row, "weight"), json!({})));
    d.insert("cardio".into(), jl(r(row, "cardio"), Value::Null));
    d.insert("settings_note".into(), r(row, "settings_note").clone());
    d.insert("updated_at".into(), r(row, "updated_at").clone());
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

pub fn row_to_exercise_def(row: &Obj) -> Value {
    let mut d = extra_of(row);
    for k in ["id", "name", "type", "machine_id"] {
        d.insert(k.into(), r(row, k).clone());
    }
    d.insert("muscles".into(), jl(r(row, "muscles"), json!([])));
    d.insert("description".into(), r(row, "description").clone());
    d.insert("aliases".into(), jl(r(row, "aliases"), json!([])));
    d.insert("updated_at".into(), r(row, "updated_at").clone());
    d.insert("deleted".into(), b(row, "deleted"));
    Value::Object(d)
}

/// `row_to_<table>`
pub fn row_to(table: &str, row: &Obj) -> Value {
    match table {
        "notes" => row_to_note(row),
        "workouts" => row_to_workout(row),
        "routines" => row_to_routine(row),
        "gyms" => row_to_gym(row),
        "feedback" => row_to_feedback(row),
        "food" => row_to_food(row),
        "day_marks" => row_to_day_mark(row),
        "machines" => row_to_machine(row),
        _ => row_to_exercise_def(row),
    }
}

/// The GET list routes: (table, ORDER BY) per path, exactly as main.py.
pub fn list_spec(path: &str) -> Option<(&'static str, &'static str)> {
    Some(match path {
        "/api/workouts" => (
            "workouts",
            "COALESCE(NULLIF(start_at,''), date, updated_at) DESC",
        ),
        "/api/feedback" => ("feedback", "created_at DESC"),
        "/api/food" => ("food", "date DESC, time DESC"),
        "/api/day_marks" => ("day_marks", "date DESC"),
        "/api/machines" => ("machines", "name"),
        "/api/exercise_defs" => ("exercise_defs", "name"),
        "/api/gyms" => ("gyms", "name"),
        "/api/routines" => ("routines", "updated_at DESC"),
        "/api/notes" => ("notes", "updated_at DESC"),
        _ => return None,
    })
}

/// A GET list: the caller's non-deleted rows (food: optional exact `date` filter when non-empty).
pub fn list_rows(
    cn: &Connection,
    path: &str,
    uid: &str,
    date: Option<&str>,
) -> ApiResult<Vec<Value>> {
    let Some((table, order)) = list_spec(path) else {
        return Ok(vec![]);
    };
    let rows = match date {
        Some(d) if table == "food" && !d.is_empty() => query_rows(
            cn,
            &format!(
                "SELECT * FROM {table} WHERE user_id=? AND deleted=0 AND date=? ORDER BY {order}"
            ),
            &[&uid, &d],
        )?,
        _ => query_rows(
            cn,
            &format!("SELECT * FROM {table} WHERE user_id=? AND deleted=0 ORDER BY {order}"),
            &[&uid],
        )?,
    };
    Ok(rows.iter().map(|r| row_to(table, r)).collect())
}
