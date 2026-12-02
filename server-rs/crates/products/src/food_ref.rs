//! Food reference data (food_ref.py + the storage half of food_rules.py): `/api/nutrients`, `/api/ingredients`,
//! `/api/dishes_ref` (paged deltas with tombstones) and the admin list/get/edit/delete/import/stats routes.
//! Public reference data only: no user data anywhere in these tables.
use crate::common::{canon, like, parse_json, row_map};
use crate::rules::{self, nutrients, CONFIDENCE, DISH_CATEGORIES, GROUPS, IMPORT_MAX};
use axum::body::Bytes;
use axum::http::HeaderValue;
use gb_core::extract::lax_bool_value;
use gb_core::prelude::*;
use rusqlite::Connection;

const DELTA_DEFAULT: i64 = 200;
const DELTA_MAX: i64 = 500;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Ingredients,
    Dishes,
}

impl Kind {
    fn table(self) -> &'static str {
        match self {
            Kind::Ingredients => "ingredients",
            Kind::Dishes => "dishes_ref",
        }
    }
    /// `food_ref_meta` counter name.
    fn counter(self) -> &'static str {
        match self {
            Kind::Ingredients => "ingredients",
            Kind::Dishes => "dishes",
        }
    }
    fn not_found(self) -> ApiError {
        match self {
            Kind::Ingredients => ApiError::detail(404, "ingredient not found"),
            Kind::Dishes => ApiError::detail(404, "dish not found"),
        }
    }
    fn public(self, r: &Map<String, Value>) -> Value {
        match self {
            Kind::Ingredients => ingredient_public(r),
            Kind::Dishes => dish_public(r),
        }
    }
}

// ----------------------------------------------------------------------------------------------- storage
fn s(r: &Map<String, Value>, k: &str) -> Value {
    r.get(k).cloned().unwrap_or(Value::Null)
}

fn loads(r: &Map<String, Value>, k: &str, default: Value) -> Value {
    pyjson::loads_or(r.get(k).and_then(|v| v.as_str()), default)
}

fn is_deleted(r: &Map<String, Value>) -> bool {
    match r.get("deleted") {
        Some(Value::Number(n)) => n.as_f64().map(|f| f != 0.0).unwrap_or(false),
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => !s.is_empty(),
        _ => false,
    }
}

fn tombstone_shape(r: &Map<String, Value>) -> Value {
    json!({"id": s(r, "id"), "version": s(r, "version"), "deleted": true})
}

/// Phone/MCP/admin shape. Tombstones come back as {id, version, deleted: true}.
pub fn ingredient_public(r: &Map<String, Value>) -> Value {
    if is_deleted(r) {
        return tombstone_shape(r);
    }
    let n = loads(r, "nutrients", json!({}));
    let mut nut = Map::new();
    for k in &nutrients().keys {
        nut.insert(k.clone(), n.get(k).cloned().unwrap_or(Value::Null));
    }
    json!({"id": s(r, "id"), "version": s(r, "version"), "deleted": false,
           "names": {"en": s(r, "name_en"), "te": s(r, "name_te"), "aliases": loads(r, "aliases", json!([]))},
           "group": s(r, "grp"), "state": s(r, "state"), "nutrients": nut,
           "edible_pct": s(r, "edible_pct"), "factors": loads(r, "factors", json!({})),
           "unit_weights": loads(r, "unit_weights", json!({})), "source": s(r, "source"), "source_ref": s(r, "source_ref"),
           "confidence": s(r, "confidence"), "updated_at": s(r, "updated_at")})
}

pub fn dish_public(r: &Map<String, Value>) -> Value {
    if is_deleted(r) {
        return tombstone_shape(r);
    }
    let portion = match r.get("portion").and_then(|v| v.as_str()) {
        Some(p) if !p.is_empty() => pyjson::loads_or(Some(p), Value::Null),
        _ => Value::Null,
    };
    json!({"id": s(r, "id"), "version": s(r, "version"), "deleted": false,
           "names": {"en": s(r, "name_en"), "te": s(r, "name_te"), "aliases": loads(r, "aliases", json!([]))},
           "category": s(r, "category"), "ingredients": loads(r, "ingredients", json!([])), "method": s(r, "method"),
           "portion": portion, "cooked_weight_g": s(r, "cooked_weight_g"), "source": s(r, "source"),
           "notes": s(r, "notes"), "updated_at": s(r, "updated_at")})
}

fn select_row(
    c: &Connection,
    kind: Kind,
    id: &str,
    live_only: bool,
) -> ApiResult<Option<Map<String, Value>>> {
    let sql = format!(
        "SELECT * FROM {} WHERE id=?{}",
        kind.table(),
        if live_only { " AND deleted=0" } else { "" }
    );
    Ok(c.prepare_cached(&sql)?
        .query_row([id], row_map)
        .optional()?)
}

pub fn next_version(c: &Connection, kind: Kind) -> ApiResult<i64> {
    let k = kind.counter();
    c.prepare_cached("INSERT OR IGNORE INTO food_ref_meta(k, v) VALUES(?, 0)")?
        .execute([k])?;
    c.prepare_cached("UPDATE food_ref_meta SET v=v+1 WHERE k=?")?
        .execute([k])?;
    Ok(c.prepare_cached("SELECT v FROM food_ref_meta WHERE k=?")?
        .query_row([k], |r| r.get(0))?)
}

pub fn current_version(c: &Connection, kind: Kind) -> ApiResult<i64> {
    Ok(c.prepare_cached("SELECT v FROM food_ref_meta WHERE k=?")?
        .query_row([kind.counter()], |r| r.get(0))
        .optional()?
        .unwrap_or(0))
}

fn content_of(kind: Kind, r: &Map<String, Value>) -> Map<String, Value> {
    match kind.public(r) {
        Value::Object(m) => rules::content(&m),
        _ => Map::new(),
    }
}

fn text_or_null(v: &Value) -> rusqlite::types::Value {
    match v {
        Value::String(s) => rusqlite::types::Value::Text(s.clone()),
        Value::Null => rusqlite::types::Value::Null,
        other => rusqlite::types::Value::Text(canon(other)),
    }
}

fn real_or_null(v: &Value) -> rusqlite::types::Value {
    match v.as_f64() {
        Some(f) => rusqlite::types::Value::Real(f),
        None => rusqlite::types::Value::Null,
    }
}

/// food_rules `upsert_ingredient` / `upsert_dish`: "created" | "updated" | "unchanged". Caller holds the write lock.
pub fn upsert(
    c: &Connection,
    kind: Kind,
    item: &Map<String, Value>,
    ts: &str,
) -> ApiResult<&'static str> {
    let id = item
        .get("id")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let r = select_row(c, kind, &id, false)?;
    if let Some(r) = &r {
        if !is_deleted(r)
            && canon(&Value::Object(content_of(kind, r))) == canon(&Value::Object(item.clone()))
        {
            return Ok("unchanged");
        }
    }
    let v = next_version(c, kind)?;
    let names = item.get("names").cloned().unwrap_or(Value::Null);
    let en = text_or_null(&names["en"]);
    let te = text_or_null(&names["te"]);
    let aliases = canon(&names["aliases"]);
    use rusqlite::types::Value as SV;
    let get = |k: &str| item.get(k).cloned().unwrap_or(Value::Null);
    let mut vals: Vec<SV> = match kind {
        Kind::Ingredients => vec![
            en,
            te,
            SV::Text(aliases),
            text_or_null(&get("group")),
            text_or_null(&get("state")),
            SV::Text(canon(&get("nutrients"))),
            real_or_null(&get("edible_pct")),
            SV::Text(canon(&get("factors"))),
            SV::Text(canon(&get("unit_weights"))),
            text_or_null(&get("source")),
            text_or_null(&get("source_ref")),
            text_or_null(&get("confidence")),
            SV::Integer(v),
            SV::Text(ts.to_string()),
        ],
        Kind::Dishes => {
            let portion = get("portion");
            vec![
                en,
                te,
                SV::Text(aliases),
                text_or_null(&get("category")),
                SV::Text(canon(&get("ingredients"))),
                text_or_null(&get("method")),
                if crate::common::truthy(Some(&portion)) {
                    SV::Text(canon(&portion))
                } else {
                    SV::Null
                },
                real_or_null(&get("cooked_weight_g")),
                text_or_null(&get("source")),
                text_or_null(&get("notes")),
                SV::Integer(v),
                SV::Text(ts.to_string()),
            ]
        }
    };
    vals.push(SV::Text(id));
    let sql = match (kind, r.is_none()) {
        (Kind::Ingredients, true) => {
            "INSERT INTO ingredients(name_en,name_te,aliases,grp,state,nutrients,edible_pct,factors,unit_weights,source,\
             source_ref,confidence,version,updated_at,deleted,id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,?)"
        }
        (Kind::Ingredients, false) => {
            "UPDATE ingredients SET name_en=?,name_te=?,aliases=?,grp=?,state=?,nutrients=?,edible_pct=?,factors=?,\
             unit_weights=?,source=?,source_ref=?,confidence=?,version=?,updated_at=?,deleted=0 WHERE id=?"
        }
        (Kind::Dishes, true) => {
            "INSERT INTO dishes_ref(name_en,name_te,aliases,category,ingredients,method,portion,cooked_weight_g,source,\
             notes,version,updated_at,deleted,id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,0,?)"
        }
        (Kind::Dishes, false) => {
            "UPDATE dishes_ref SET name_en=?,name_te=?,aliases=?,category=?,ingredients=?,method=?,portion=?,\
             cooked_weight_g=?,source=?,notes=?,version=?,updated_at=?,deleted=0 WHERE id=?"
        }
    };
    c.prepare_cached(sql)?
        .execute(rusqlite::params_from_iter(vals))?;
    Ok(match r {
        None => "created",
        Some(r) if is_deleted(&r) => "created",
        Some(_) => "updated",
    })
}

/// Tombstone a live row (new version). False when missing or already deleted.
pub fn tombstone(c: &Connection, kind: Kind, id: &str, ts: &str) -> ApiResult<bool> {
    let d: Option<Option<i64>> = c
        .prepare_cached(&format!("SELECT deleted FROM {} WHERE id=?", kind.table()))?
        .query_row([id], |r| r.get(0))
        .optional()?;
    match d {
        None => return Ok(false),
        Some(Some(x)) if x != 0 => return Ok(false),
        _ => {}
    }
    let v = next_version(c, kind)?;
    c.prepare_cached(&format!(
        "UPDATE {} SET deleted=1, version=?, updated_at=? WHERE id=?",
        kind.table()
    ))?
    .execute(params![v, ts, id])?;
    Ok(true)
}

pub fn ingredient_exists(c: &Connection, id: &str) -> bool {
    c.prepare_cached("SELECT 1 FROM ingredients WHERE id=? AND deleted=0")
        .and_then(|mut s| s.query_row([id], |_| Ok(())).optional())
        .map(|o| o.is_some())
        .unwrap_or(false)
}

/// Live dishes whose ingredient list references `ingredient_id`.
pub fn dishes_using(c: &Connection, ingredient_id: &str) -> ApiResult<Vec<String>> {
    let mut stmt = c.prepare_cached("SELECT id, ingredients FROM dishes_ref WHERE deleted=0")?;
    let rows = stmt.query_map([], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, ings) = row?;
        let list = pyjson::loads_or(ings.as_deref(), json!([]));
        let uses = list
            .as_array()
            .map(|a| {
                a.iter()
                    .any(|i| i.get("ingredientId").and_then(|x| x.as_str()) == Some(ingredient_id))
            })
            .unwrap_or(false);
        if uses {
            out.push(id);
        }
    }
    Ok(out)
}

/// Paged delta: rows with version > since (tombstones included), ascending.
fn delta(c: &Connection, kind: Kind, since: i64, limit: i64) -> ApiResult<Value> {
    let mut stmt = c.prepare_cached(&format!(
        "SELECT * FROM {} WHERE version > ? ORDER BY version LIMIT ?",
        kind.table()
    ))?;
    let mut rows: Vec<Map<String, Value>> = stmt
        .query_map(params![since, limit + 1], row_map)?
        .collect::<Result<_, _>>()?;
    let more = rows.len() as i64 > limit;
    rows.truncate(limit as usize);
    let next = rows.last().map(|r| s(r, "version")).unwrap_or(json!(since));
    let items: Vec<Value> = rows.iter().map(|r| kind.public(r)).collect();
    Ok(
        json!({"items": items, "more": more, "next_since": next, "version": current_version(c, kind)?,
              "nutrient_list_version": nutrients().version}),
    )
}

fn round1(x: f64) -> f64 {
    format!("{:.1}", x).parse().unwrap_or(x)
}

fn stats(c: &Connection) -> ApiResult<Value> {
    let mut total = 0i64;
    let mut by_conf = Map::new();
    for k in CONFIDENCE {
        by_conf.insert(k.into(), json!(0));
    }
    let mut by_group = Map::new();
    let mut by_state = Map::new();
    let mut all_unknown = 0i64;
    let mut known_sum = 0i64;
    let inc = |m: &mut Map<String, Value>, k: String| {
        let n = m.get(&k).and_then(|v| v.as_i64()).unwrap_or(0);
        m.insert(k, json!(n + 1));
    };
    {
        let mut stmt =
            c.prepare("SELECT grp, state, confidence, nutrients FROM ingredients WHERE deleted=0")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, Option<String>>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_, Option<String>>(3)?,
            ))
        })?;
        for row in rows {
            let (g, stt, conf, nut) = row?;
            total += 1;
            inc(&mut by_conf, conf.unwrap_or_default());
            inc(&mut by_group, g.unwrap_or_default());
            inc(&mut by_state, stt.unwrap_or_default());
            let n = pyjson::loads_or(nut.as_deref(), json!({}));
            let k = n
                .as_object()
                .map(|m| m.values().filter(|v| !v.is_null()).count())
                .unwrap_or(0) as i64;
            known_sum += k;
            if k == 0 {
                all_unknown += 1;
            }
        }
    }
    let avg = if total > 0 {
        round1(known_sum as f64 / total as f64)
    } else {
        0.0
    };
    let live: std::collections::HashSet<String> = {
        let mut stmt = c.prepare("SELECT id FROM ingredients WHERE deleted=0")?;
        let v: Vec<String> = stmt
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        v.into_iter().collect()
    };
    let mut dtotal = 0i64;
    let mut by_cat = Map::new();
    let mut broken = 0i64;
    {
        let mut stmt = c.prepare("SELECT category, ingredients FROM dishes_ref WHERE deleted=0")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, Option<String>>(0)?,
                r.get::<_, Option<String>>(1)?,
            ))
        })?;
        for row in rows {
            let (cat, ings) = row?;
            dtotal += 1;
            inc(&mut by_cat, cat.unwrap_or_default());
            let list = pyjson::loads_or(ings.as_deref(), json!([]));
            let bad = list
                .as_array()
                .map(|a| {
                    a.iter().any(|i| {
                        !live.contains(
                            i.get("ingredientId")
                                .and_then(|x| x.as_str())
                                .unwrap_or("\u{0}"),
                        )
                    })
                })
                .unwrap_or(false);
            if bad {
                broken += 1;
            }
        }
    }
    Ok(json!({
        "ingredients": {"total": total, "by_confidence": by_conf, "by_group": by_group, "by_state": by_state,
                        "all_unknown": all_unknown, "avg_known_nutrients": avg},
        "dishes": {"total": dtotal, "by_category": by_cat, "broken_references": broken},
        "nutrient_count": nutrients().keys.len(),
        "nutrient_list_version": nutrients().version,
        "versions": {"ingredients": current_version(c, Kind::Ingredients)?, "dishes": current_version(c, Kind::Dishes)?},
    }))
}

// ------------------------------------------------------------------------------------------- phone routes
pub async fn get_nutrients(_u: SyncUser) -> Json<Value> {
    Json(nutrients().doc.clone())
}

#[derive(Deserialize)]
pub struct DeltaQ {
    #[serde(default)]
    since: Option<i64>,
    #[serde(default)]
    limit: Option<i64>,
}

async fn delta_route(st: AppState, kind: Kind, q: DeltaQ) -> ApiResult<Json<Value>> {
    let since = q.since.unwrap_or(0);
    if since < 0 {
        return Err(ApiError::detail(400, "since must be 0 or more"));
    }
    let limit = q.limit.unwrap_or(DELTA_DEFAULT).clamp(1, DELTA_MAX);
    Ok(Json(
        st.db.read(move |c| delta(c, kind, since, limit)).await?,
    ))
}

pub async fn get_ingredients(
    State(st): State<AppState>,
    _u: SyncUser,
    Q(q): Q<DeltaQ>,
) -> ApiResult<Json<Value>> {
    delta_route(st, Kind::Ingredients, q).await
}

pub async fn get_dishes(
    State(st): State<AppState>,
    _u: SyncUser,
    Q(q): Q<DeltaQ>,
) -> ApiResult<Json<Value>> {
    delta_route(st, Kind::Dishes, q).await
}

// ------------------------------------------------------------------------------------------- admin routes
fn body_json(b: &[u8]) -> ApiResult<Value> {
    parse_json(b).ok_or_else(|| ApiError::detail(400, "body must be JSON"))
}

/// FastAPI `bool` query parameter (pydantic lax set); anything else -> 422.
fn query_bool(raw: Option<&String>, name: &str) -> ApiResult<bool> {
    match raw {
        None => Ok(false),
        Some(s) => lax_bool_value(&Value::String(s.clone())).ok_or_else(|| {
            ApiError::validation(
                vec![json!("query"), json!(name)],
                "Input should be a valid boolean",
                "bool_parsing",
            )
        }),
    }
}

fn query_int(raw: Option<&String>, name: &str, default: i64) -> ApiResult<i64> {
    match raw {
        None => Ok(default),
        Some(s) => s.trim().parse::<i64>().map_err(|_| {
            ApiError::validation(
                vec![json!("query"), json!(name)],
                "Input should be a valid integer, unable to parse string as an integer",
                "int_parsing",
            )
        }),
    }
}

type RawQ = axum::extract::Query<std::collections::HashMap<String, String>>;

pub async fn import(st: AppState, kind: Kind, q: RawQ, body: Bytes) -> ApiResult<Json<Value>> {
    let dry_run = query_bool(q.get("dry_run"), "dry_run")?;
    let body = body_json(&body)?;
    let items = match &body {
        Value::Object(m) => m.get("items").cloned().unwrap_or(Value::Null),
        other => other.clone(),
    };
    let Value::Array(items) = items else {
        return Err(ApiError::detail(
            400,
            "body must be a JSON array (or {\"items\": [...]})",
        ));
    };
    if items.len() > IMPORT_MAX {
        return Err(ApiError::detail(
            400,
            format!("at most {IMPORT_MAX} rows per import"),
        ));
    }
    let ts = now_iso();
    let report = st
        .db
        .write(move |c| {
            let (mut created, mut updated, mut unchanged) = (0i64, 0i64, 0i64);
            let mut rejected: Vec<Value> = Vec::new();
            let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
            for (i, raw) in items.iter().enumerate() {
                let rid = raw.get("id").filter(|v| v.is_string()).cloned().unwrap_or(Value::Null);
                let cleaned = match kind {
                    Kind::Ingredients => rules::clean_ingredient(raw),
                    Kind::Dishes => {
                        let mut known = |id: &str| ingredient_exists(c, id);
                        rules::clean_dish(raw, Some(&mut known as &mut dyn FnMut(&str) -> bool))
                    }
                };
                let item = cleaned.and_then(|item| {
                    let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
                    if seen.contains(&id) {
                        return Err(vec!["duplicate id in this import".to_string()]);
                    }
                    seen.insert(id);
                    Ok(item)
                });
                let item = match item {
                    Ok(x) => x,
                    Err(reasons) => {
                        rejected.push(json!({"index": i, "id": rid, "reasons": reasons}));
                        continue;
                    }
                };
                let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if dry_run {
                    let prev: Option<Option<i64>> = c
                        .prepare_cached(&format!("SELECT deleted FROM {} WHERE id=?", kind.table()))?
                        .query_row([&id], |r| r.get(0))
                        .optional()?;
                    match prev {
                        Some(d) if d.unwrap_or(0) == 0 => updated += 1,
                        _ => created += 1,
                    }
                    continue;
                }
                match upsert(c, kind, &item, &ts)? {
                    "created" => created += 1,
                    "updated" => updated += 1,
                    _ => unchanged += 1,
                }
            }
            Ok(json!({"created": created, "updated": updated, "unchanged": unchanged, "rejected": rejected,
                      "dry_run": dry_run, "version": current_version(c, kind)?}))
        })
        .await?;
    Ok(Json(report))
}

pub async fn import_ingredients(
    State(st): State<AppState>,
    q: RawQ,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    import(st, Kind::Ingredients, q, body).await
}

pub async fn import_dishes(
    State(st): State<AppState>,
    q: RawQ,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    import(st, Kind::Dishes, q, body).await
}

pub async fn ingredient_stats(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(st.db.read(stats).await?))
}

fn total_count_response(rows: Vec<Value>, total: i64) -> Response {
    let mut r = Json(Value::Array(rows)).into_response();
    if let Ok(v) = HeaderValue::from_str(&total.to_string()) {
        r.headers_mut().insert("x-total-count", v);
    }
    r
}

async fn search(
    st: AppState,
    kind: Kind,
    query: String,
    filters: Vec<(&'static str, String)>,
    limit: i64,
    offset: i64,
) -> ApiResult<Response> {
    let (rows, total) = st
        .db
        .read(move |c| {
            let mut wh: Vec<String> = vec!["deleted=0".into()];
            let mut a: Vec<rusqlite::types::Value> = Vec::new();
            if !crate::common::py_strip(&query).is_empty() {
                let l = like(&query);
                wh.push(
                    "(id LIKE ? ESCAPE '!' OR name_en LIKE ? ESCAPE '!' OR name_te LIKE ? ESCAPE '!' OR aliases LIKE ? ESCAPE '!')"
                        .into(),
                );
                for _ in 0..4 {
                    a.push(l.clone().into());
                }
            }
            for (col, v) in filters {
                if !v.is_empty() {
                    wh.push(format!("{col}=?"));
                    a.push(v.into());
                }
            }
            let w = format!(" WHERE {}", wh.join(" AND "));
            let limit = limit.clamp(1, 200);
            let offset = offset.max(0);
            let total: i64 = c
                .prepare(&format!("SELECT COUNT(*) FROM {}{w}", kind.table()))?
                .query_row(rusqlite::params_from_iter(a.clone()), |r| r.get(0))?;
            a.push(limit.into());
            a.push(offset.into());
            let mut stmt =
                c.prepare(&format!("SELECT * FROM {}{w} ORDER BY name_en COLLATE NOCASE, id LIMIT ? OFFSET ?", kind.table()))?;
            let rows: Vec<Map<String, Value>> =
                stmt.query_map(rusqlite::params_from_iter(a), row_map)?.collect::<Result<_, _>>()?;
            Ok((rows.iter().map(|r| kind.public(r)).collect::<Vec<_>>(), total))
        })
        .await?;
    Ok(total_count_response(rows, total))
}

pub async fn list_ingredients(State(st): State<AppState>, q: RawQ) -> ApiResult<Response> {
    let group = q.get("group").cloned().unwrap_or_default();
    let conf = q.get("confidence").cloned().unwrap_or_default();
    let limit = query_int(q.get("limit"), "limit", 50)?;
    let offset = query_int(q.get("offset"), "offset", 0)?;
    if !group.is_empty() && !GROUPS.contains(&group.as_str()) {
        return Err(ApiError::detail(
            400,
            format!("group must be one of: {}", GROUPS.join(", ")),
        ));
    }
    if !conf.is_empty() && !CONFIDENCE.contains(&conf.as_str()) {
        return Err(ApiError::detail(
            400,
            format!("confidence must be one of: {}", CONFIDENCE.join(", ")),
        ));
    }
    let query = q.get("query").cloned().unwrap_or_default();
    search(
        st,
        Kind::Ingredients,
        query,
        vec![("grp", group), ("confidence", conf)],
        limit,
        offset,
    )
    .await
}

pub async fn list_dishes(State(st): State<AppState>, q: RawQ) -> ApiResult<Response> {
    let cat = q.get("category").cloned().unwrap_or_default();
    let limit = query_int(q.get("limit"), "limit", 50)?;
    let offset = query_int(q.get("offset"), "offset", 0)?;
    if !cat.is_empty() && !DISH_CATEGORIES.contains(&cat.as_str()) {
        return Err(ApiError::detail(
            400,
            format!("category must be one of: {}", DISH_CATEGORIES.join(", ")),
        ));
    }
    let query = q.get("query").cloned().unwrap_or_default();
    search(
        st,
        Kind::Dishes,
        query,
        vec![("category", cat)],
        limit,
        offset,
    )
    .await
}

pub async fn get_one(st: AppState, kind: Kind, id: String) -> ApiResult<Json<Value>> {
    let r = st
        .db
        .read(move |c| Ok(select_row(c, kind, &id, true)?.map(|r| kind.public(&r))))
        .await?;
    r.map(Json).ok_or_else(|| kind.not_found())
}

pub async fn edit(st: AppState, kind: Kind, id: String, body: Bytes) -> ApiResult<Response> {
    let patch = body_json(&body)?;
    let Value::Object(patch) = patch else {
        return Err(ApiError::detail(400, "body must be a JSON object"));
    };
    let ts = now_iso();
    let out = st
        .db
        .write(move |c| {
            let Some(r) = select_row(c, kind, &id, true)? else { return Err(kind.not_found()) };
            let public = match kind.public(&r) {
                Value::Object(m) => m,
                _ => Map::new(),
            };
            let cleaned = match kind {
                Kind::Ingredients => {
                    let mut p = patch.clone();
                    p.insert("id".into(), json!(id));
                    let mut merged = rules::merge(&public, &p, true);
                    merged.insert("id".into(), json!(id));
                    rules::clean_ingredient(&Value::Object(merged))
                }
                Kind::Dishes => {
                    let mut merged = rules::merge(&public, &patch, false);
                    merged.insert("id".into(), json!(id));
                    let mut known = |x: &str| ingredient_exists(c, x);
                    rules::clean_dish(&Value::Object(merged), Some(&mut known as &mut dyn FnMut(&str) -> bool))
                }
            };
            let item = match cleaned {
                Ok(i) => i,
                Err(reasons) => {
                    return Err(ApiError::json(
                        400,
                        json!({"error": "bad_request", "message": reasons.join("; "), "reasons": reasons}),
                    ))
                }
            };
            upsert(c, kind, &item, &ts)?;
            Ok(select_row(c, kind, &id, false)?.map(|r| kind.public(&r)).unwrap_or(Value::Null))
        })
        .await?;
    Ok(Json(out).into_response())
}

pub async fn delete_row(st: AppState, kind: Kind, id: String, q: RawQ) -> ApiResult<Response> {
    let force = if kind == Kind::Ingredients {
        query_bool(q.get("force"), "force")?
    } else {
        false
    };
    let ts = now_iso();
    let res = st
        .db
        .write(move |c| {
            if kind == Kind::Ingredients {
                let used = dishes_using(c, &id)?;
                if !used.is_empty() && !force {
                    let first: Vec<String> = used.into_iter().take(20).collect();
                    return Err(ApiError::json(
                        409,
                        json!({"error": "in_use", "message": "dishes use this ingredient; pass force=true", "dishes": first}),
                    ));
                }
            }
            tombstone(c, kind, &id, &ts)
        })
        .await?;
    if !res {
        return Err(kind.not_found());
    }
    Ok(Json(json!({"ok": true})).into_response())
}

pub async fn get_ingredient(
    State(st): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<Value>> {
    get_one(st, Kind::Ingredients, id).await
}

pub async fn edit_ingredient(
    State(st): State<AppState>,
    Path(id): Path<String>,
    body: Bytes,
) -> ApiResult<Response> {
    edit(st, Kind::Ingredients, id, body).await
}

pub async fn delete_ingredient(
    State(st): State<AppState>,
    Path(id): Path<String>,
    q: RawQ,
) -> ApiResult<Response> {
    delete_row(st, Kind::Ingredients, id, q).await
}

pub async fn get_dish(
    State(st): State<AppState>,
    Path(id): Path<String>,
) -> ApiResult<Json<Value>> {
    get_one(st, Kind::Dishes, id).await
}

pub async fn edit_dish(
    State(st): State<AppState>,
    Path(id): Path<String>,
    body: Bytes,
) -> ApiResult<Response> {
    edit(st, Kind::Dishes, id, body).await
}

pub async fn delete_dish(
    State(st): State<AppState>,
    Path(id): Path<String>,
    q: RawQ,
) -> ApiResult<Response> {
    delete_row(st, Kind::Dishes, id, q).await
}
