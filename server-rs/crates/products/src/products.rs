//! Shared ANONYMOUS product database (products.py): phone routes `/api/products*` and admin `/admin/products*`.
//! Nothing here stores who contributed what; only the three counters on `users` are bumped when NEW information
//! is accepted. Barcodes are stored exactly as sent; lookups fall back to the GS1-equivalent spelling.
use crate::common::{like, parse_json, row_map, sqlv};
use crate::rules::{self, nutrition_empty, NUTRIENT_COLS, STATES};
use axum::body::{Body, Bytes};
use axum::http::{header, HeaderMap, HeaderValue};
use gb_core::gs1::{self, PHOTO_EXTS, ROLES};
use gb_core::prelude::*;
use http_body_util::BodyExt;
use rusqlite::Connection;
use std::path::{Path as FsPath, PathBuf};

pub const PHOTO_MAX: usize = 8 * 1024 * 1024;
const RATE_LIMIT: usize = 120;
const RATE_WINDOW_S: f64 = 3600.0;
const STATUS_MAX: usize = 50;
const STATUS_LIMIT: usize = 240;
const SEEN_MAX_COUNT: i64 = 1000;
const SEEN_MAX_KEYS: usize = 500;
const SEEN_LIMIT: usize = 60;
const FILL_FIELDS: [&str; 8] = [
    "name",
    "brand",
    "quantity",
    "serving_size_g",
    "ingredients_text",
    "name_te",
    "ingredients_te",
    "preservatives_text",
];

// ------------------------------------------------------------------------------------------------- helpers
fn bad_request(msg: impl Into<String>) -> ApiError {
    ApiError::plain(400, "bad_request", msg)
}

fn check_bc(bc: &str) -> ApiResult<()> {
    if util::is_barcode(bc) {
        Ok(())
    } else {
        Err(ApiError::detail(400, "barcode must be 8-14 digits"))
    }
}

fn check_role(role: &str) -> ApiResult<()> {
    if gs1::is_role(role) {
        Ok(())
    } else {
        Err(ApiError::detail(
            400,
            "role must be nutrition, ingredients or product",
        ))
    }
}

/// Per-user in-memory limit (never persisted). `bucket` separates status/seen from product writes.
fn rate_check(st: &AppState, uid: &str, bucket: &str, limit: usize) -> ApiResult<()> {
    let key = if bucket.is_empty() {
        format!("product_writes|{uid}")
    } else {
        format!("product_writes|{uid}:{bucket}")
    };
    let wait = st.limiter.hit(&key, limit, RATE_WINDOW_S);
    if wait > 0 {
        return Err(
            ApiError::detail(429, "too many product requests, try again later")
                .with_header("retry-after", wait.to_string()),
        );
    }
    Ok(())
}

/// MIME from magic bytes only (the Content-Type header is ignored).
pub fn sniff_image(d: &[u8]) -> Option<&'static str> {
    if d.starts_with(b"\xff\xd8\xff") {
        Some("image/jpeg")
    } else if d.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if d.len() >= 12 && &d[..4] == b"RIFF" && &d[8..12] == b"WEBP" {
        Some("image/webp")
    } else {
        None
    }
}

fn ext_of(mime: &str) -> &'static str {
    PHOTO_EXTS
        .iter()
        .find(|(_, m)| *m == mime)
        .map(|(e, _)| *e)
        .unwrap_or("jpg")
}

fn has_any_photo(data: &FsPath, bc: &str) -> bool {
    ROLES.iter().any(|r| gs1::photo_file(data, bc, r).is_some())
}

fn photo_flags(data: &FsPath, bc: &str) -> Value {
    let mut m = Map::new();
    for r in ROLES {
        m.insert(
            r.into(),
            Value::Bool(gs1::photo_file(data, bc, r).is_some()),
        );
    }
    Value::Object(m)
}

fn remove_photo(data: &FsPath, bc: &str, role: &str) -> bool {
    let d = gs1::products_dir(data).join(bc);
    let mut n = false;
    for (ext, _) in PHOTO_EXTS {
        if std::fs::remove_file(d.join(format!("{role}.{ext}"))).is_ok() {
            n = true;
        }
    }
    n
}

/// Write a photo atomically (caller holds the write lock). Without `replace`, false when the slot is filled.
fn store_photo(
    data: &FsPath,
    bc: &str,
    role: &str,
    bytes: &[u8],
    mime: &str,
    replace: bool,
) -> std::io::Result<bool> {
    if !replace && gs1::photo_file(data, bc, role).is_some() {
        return Ok(false);
    }
    let d = gs1::products_dir(data).join(bc);
    std::fs::create_dir_all(&d)?;
    let tmp = d.join(format!(".{role}.{}.part", util::token_hex(4)));
    let res = (|| {
        std::fs::write(&tmp, bytes)?;
        remove_photo(data, bc, role);
        std::fs::rename(&tmp, d.join(format!("{role}.{}", ext_of(mime))))
    })();
    let _ = std::fs::remove_file(&tmp);
    res.map(|_| true)
}

/// Product photos on disk (validated barcodes only).
fn count_photos(data: &FsPath) -> usize {
    let Ok(rd) = std::fs::read_dir(gs1::products_dir(data)) else {
        return 0;
    };
    let mut n = 0;
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if e.path().is_dir() && util::is_barcode(&name) {
            n += ROLES
                .iter()
                .filter(|r| gs1::photo_file(data, &name, r).is_some())
                .count();
        }
    }
    n
}

/// Raw photo body with the 8 MiB cap -> bytes or the products 413 answer.
async fn read_photo_body(headers: &HeaderMap, body: Body) -> ApiResult<Vec<u8>> {
    let too_large = || {
        ApiError::json(
            413,
            json!({"accepted": false, "reason": "too_large", "limit": PHOTO_MAX}),
        )
    };
    let mut over = false;
    if let Some(cl) = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
    {
        if !cl.is_empty()
            && cl.bytes().all(|b| b.is_ascii_digit())
            && cl
                .parse::<u128>()
                .map(|n| n > PHOTO_MAX as u128)
                .unwrap_or(true)
        {
            over = true;
        }
    }
    let mut body = body;
    let mut buf: Vec<u8> = Vec::new();
    while let Some(fr) = body.frame().await {
        // a read error here is the middleware's body cap (it answers 413 itself) or a dropped client
        let fr = fr.map_err(|_| too_large())?;
        if let Ok(d) = fr.into_data() {
            if over {
                continue; // drain (the middleware caps it at 9 MiB) so the client reads the 413 instead of a reset
            }
            buf.extend_from_slice(&d);
            if buf.len() > PHOTO_MAX {
                over = true;
                buf = Vec::new();
            }
        }
    }
    if over {
        return Err(too_large());
    }
    Ok(buf)
}

fn not_an_image() -> ApiError {
    ApiError::json(
        415,
        json!({"accepted": false, "reason": "not_an_image", "message": "photo must be a JPEG, PNG or WebP image"}),
    )
}

async fn photo_response(path: PathBuf) -> ApiResult<Response> {
    let bytes = tokio::fs::read(&path).await?;
    let mut r = Response::new(Body::from(bytes));
    let h = r.headers_mut();
    h.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static(gs1::mime_of(&path)),
    );
    h.insert(
        "x-content-type-options",
        HeaderValue::from_static("nosniff"),
    );
    h.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_static("private, no-store"),
    );
    h.insert(
        "content-security-policy",
        HeaderValue::from_static("default-src 'none'; sandbox"),
    );
    Ok(r)
}

fn select_product(c: &Connection, bc: &str) -> ApiResult<Option<Map<String, Value>>> {
    Ok(c.prepare_cached("SELECT * FROM products WHERE barcode=?")?
        .query_row([bc], row_map)
        .optional()?)
}

fn exists(c: &Connection, bc: &str) -> ApiResult<bool> {
    Ok(c.prepare_cached("SELECT 1 FROM products WHERE barcode=?")?
        .query_row([bc], |_| Ok(()))
        .optional()?
        .is_some())
}

/// The stored spelling of `bc`: itself when a product exists under it, else its GS1 equivalent when THAT exists.
fn resolve_barcode(c: &Connection, bc: &str) -> ApiResult<String> {
    if exists(c, bc)? {
        return Ok(bc.to_string());
    }
    if let Some(eq) = gs1::gs1_equivalent(bc) {
        if exists(c, &eq)? {
            return Ok(eq);
        }
    }
    Ok(bc.to_string())
}

/// 'none' -> 'processing' once a product has photos but no nutrition yet. Never touches other states.
fn auto_state(c: &Connection, bc: &str, has_photos: bool) -> ApiResult<()> {
    if !has_photos {
        return Ok(());
    }
    if let Some(r) = select_product(c, bc)? {
        if r.get("analysis_state").and_then(|v| v.as_str()) == Some("none") && nutrition_empty(&r) {
            c.prepare_cached("UPDATE products SET analysis_state='processing' WHERE barcode=?")?
                .execute([bc])?;
        }
    }
    Ok(())
}

fn bump(c: &Connection, uid: &str, ts: &str, products: i64, photos: i64) -> ApiResult<()> {
    c.prepare_cached(
        "UPDATE users SET contrib_products=contrib_products+?, contrib_photos=contrib_photos+?, last_contrib_at=? \
         WHERE id=?",
    )?
    .execute(params![products, photos, ts, uid])?;
    Ok(())
}

fn col(r: &Map<String, Value>, k: &str) -> Value {
    r.get(k).cloned().unwrap_or(Value::Null)
}

/// Phone/MCP shape; `admin` adds created_at, updated_at, seen_count, analysed_at.
pub fn product_dict(r: &Map<String, Value>, photos: Value, admin: bool) -> Value {
    let mut nut = Map::new();
    for (k, c) in rules::NUTRIENT_KEYS.iter().zip(NUTRIENT_COLS) {
        nut.insert((*k).into(), col(r, c));
    }
    let state = match r.get("analysis_state") {
        Some(Value::String(s)) if !s.is_empty() => Value::String(s.clone()),
        _ => Value::String("none".into()),
    };
    let mut d = json!({
        "barcode": col(r, "barcode"), "name": col(r, "name"), "brand": col(r, "brand"), "quantity": col(r, "quantity"),
        "serving_size_g": col(r, "serving_size_g"), "nutrients": nut, "ingredients_text": col(r, "ingredients_text"),
        "source": col(r, "source"), "photos": photos, "name_te": col(r, "name_te"),
        "ingredients_te": col(r, "ingredients_te"), "preservatives": col(r, "preservatives_text"),
        "analysis_state": state, "analysis_note": col(r, "analysis_note"),
    });
    if admin {
        for k in ["created_at", "updated_at", "seen_count", "analysed_at"] {
            d[k] = col(r, k);
        }
    }
    d
}

fn is_empty_val(v: Option<&Value>) -> bool {
    match v {
        None | Some(Value::Null) => true,
        Some(Value::String(s)) => s.is_empty(),
        _ => false,
    }
}

// -------------------------------------------------------------------------------------------- phone routes
pub async fn post_product(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    rate_check(&st, &u.id, "", RATE_LIMIT)?;
    let Some(body) = parse_json(&body) else {
        return Err(bad_request("body must be JSON"));
    };
    if !body.is_object() {
        return Err(bad_request("body must be a JSON object"));
    }
    if !rules::valid_barcode(body.get("barcode")) {
        return Err(bad_request("barcode must be 8-14 digits"));
    }
    let bc = body["barcode"].as_str().unwrap_or_default().to_string();
    let new = rules::clean_product(&body, false, false).map_err(bad_request)?;
    let ts = now_iso();
    let data = st.cfg.data.clone();
    let uid = u.id.clone();
    let out = st
        .db
        .write(move |c| {
            let bc = resolve_barcode(c, &bc)?;
            let any_nut = NUTRIENT_COLS
                .iter()
                .any(|k| !new.get(*k).map(|v| v.is_null()).unwrap_or(true));
            match select_product(c, &bc)? {
                None => {
                    if !crate::common::truthy(new.get("name")) {
                        return Err(bad_request("name is required"));
                    }
                    let mut cols: Vec<String> =
                        vec!["barcode".into(), "created_at".into(), "updated_at".into()];
                    let mut vals: Vec<rusqlite::types::Value> =
                        vec![bc.clone().into(), ts.clone().into(), ts.clone().into()];
                    for (k, v) in &new {
                        cols.push(k.clone());
                        vals.push(sqlv(v));
                    }
                    let sql = format!(
                        "INSERT INTO products({}) VALUES({})",
                        cols.join(","),
                        vec!["?"; cols.len()].join(",")
                    );
                    c.execute(&sql, rusqlite::params_from_iter(vals))?;
                    let mut added = FILL_FIELDS
                        .iter()
                        .filter(|f| !new.get(**f).map(|v| v.is_null()).unwrap_or(true))
                        .count();
                    added += any_nut as usize;
                    auto_state(c, &bc, has_any_photo(&data, &bc))?;
                    bump(c, &uid, &ts, 1, 0)?;
                    Ok(json!({"created": true, "fields_added": added, "counted": 1}))
                }
                Some(cur) => {
                    // existing product: fill only what is empty; never overwrite
                    let mut upd: Vec<(String, Value)> = Vec::new();
                    let mut added = 0usize;
                    for f in FILL_FIELDS {
                        let nv = new.get(f).cloned().unwrap_or(Value::Null);
                        if is_empty_val(cur.get(f)) && !nv.is_null() {
                            upd.push((f.to_string(), nv));
                            added += 1;
                        }
                    }
                    if nutrition_empty(&cur) && any_nut {
                        for k in NUTRIENT_COLS {
                            let nv = new.get(k).cloned().unwrap_or(Value::Null);
                            if !nv.is_null() {
                                upd.push((k.to_string(), nv));
                            }
                        }
                        added += 1;
                    }
                    if added == 0 {
                        return Ok(json!({"created": false, "fields_added": 0, "counted": 0}));
                    }
                    let sets: Vec<String> = upd.iter().map(|(k, _)| format!("{k}=?")).collect();
                    let mut vals: Vec<rusqlite::types::Value> =
                        upd.iter().map(|(_, v)| sqlv(v)).collect();
                    vals.push(ts.clone().into());
                    vals.push(bc.clone().into());
                    c.execute(
                        &format!(
                            "UPDATE products SET {}, updated_at=? WHERE barcode=?",
                            sets.join(",")
                        ),
                        rusqlite::params_from_iter(vals),
                    )?;
                    auto_state(c, &bc, has_any_photo(&data, &bc))?;
                    bump(c, &uid, &ts, 1, 0)?; // once per request at most
                    Ok(json!({"created": false, "fields_added": added, "counted": 1}))
                }
            }
        })
        .await?;
    Ok(Json(out))
}

/// Batch analysis status. Ready products whole; others {barcode, analysis_state[, analysis_note]}.
pub async fn status(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    rate_check(&st, &u.id, "status", STATUS_LIMIT)?;
    let Some(body) = parse_json(&body) else {
        return Err(bad_request("body must be JSON"));
    };
    let Some(bcs) = body
        .as_object()
        .and_then(|m| m.get("barcodes"))
        .and_then(|v| v.as_array())
    else {
        return Err(bad_request("barcodes must be a list"));
    };
    if bcs.len() > STATUS_MAX {
        return Err(bad_request(format!(
            "at most {STATUS_MAX} barcodes per request"
        )));
    }
    if !bcs.iter().all(|b| rules::valid_barcode(Some(b))) {
        return Err(bad_request("every barcode must be 8-14 digits"));
    }
    let mut order: Vec<String> = Vec::new();
    for b in bcs {
        let s = b.as_str().unwrap_or_default().to_string();
        if !order.contains(&s) {
            order.push(s);
        }
    }
    let data = st.cfg.data.clone();
    let items = st
        .db
        .read(move |c| {
            let mut items = Vec::new();
            for b in &order {
                let stored = resolve_barcode(c, b)?;
                match select_product(c, &stored)? {
                    None => items.push(json!({"barcode": b, "analysis_state": "unknown"})),
                    Some(r) => {
                        let state = r
                            .get("analysis_state")
                            .and_then(|v| v.as_str())
                            .unwrap_or("")
                            .to_string();
                        if state == "ready" {
                            let rb = r
                                .get("barcode")
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string();
                            let mut it = product_dict(&r, photo_flags(&data, &rb), false);
                            if rb != *b {
                                it["barcode"] = json!(b);
                                it["stored_barcode"] = json!(rb);
                            }
                            items.push(it);
                        } else {
                            let mut it =
                                json!({"barcode": b, "analysis_state": col(&r, "analysis_state")});
                            if state == "needs_photo" {
                                it["analysis_note"] = col(&r, "analysis_note");
                            }
                            items.push(it);
                        }
                    }
                }
            }
            Ok(items)
        })
        .await?;
    Ok(Json(json!({ "items": items })))
}

/// Anonymous popularity counters: seen_count += n per barcode.
pub async fn seen(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    rate_check(&st, &u.id, "seen", SEEN_LIMIT)?;
    let Some(body) = parse_json(&body) else {
        return Err(bad_request("body must be JSON"));
    };
    let counts = body
        .as_object()
        .and_then(|m| m.get("counts"))
        .and_then(|v| v.as_object());
    let Some(counts) = counts.filter(|m| m.len() <= SEEN_MAX_KEYS) else {
        return Err(bad_request(format!(
            "counts must be an object of at most {SEEN_MAX_KEYS} barcodes"
        )));
    };
    let mut list: Vec<(String, i64)> = Vec::new();
    for (b, n) in counts {
        let n = match n {
            Value::Number(x) if x.is_i64() || x.is_u64() => x.as_i64(),
            _ => None,
        };
        match n {
            Some(n) if util::is_barcode(b) && (0..=SEEN_MAX_COUNT).contains(&n) => {
                list.push((b.clone(), n))
            }
            _ => {
                return Err(bad_request(format!(
                    "each count must be a whole number 0-{SEEN_MAX_COUNT} for a valid barcode"
                )))
            }
        }
    }
    let total = list.len();
    let updated = st
        .db
        .write(move |c| {
            let mut updated = 0usize;
            for (b, n) in &list {
                if *n != 0 {
                    updated += c
                        .prepare_cached(
                            "UPDATE products SET seen_count=seen_count+? WHERE barcode=?",
                        )?
                        .execute(params![n, b])?;
                }
            }
            Ok(updated)
        })
        .await?;
    Ok(Json(
        json!({"updated": updated, "ignored": total - updated}),
    ))
}

pub async fn get_product_inner(st: AppState, barcode: String) -> ApiResult<Json<Value>> {
    check_bc(&barcode)?;
    let data = st.cfg.data.clone();
    let r = st
        .db
        .read(move |c| {
            let bc = resolve_barcode(c, &barcode)?;
            Ok(select_product(c, &bc)?.map(|r| {
                let rb = r
                    .get("barcode")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                product_dict(&r, photo_flags(&data, &rb), false)
            }))
        })
        .await?;
    r.map(Json)
        .ok_or_else(|| ApiError::detail(404, "product not found"))
}

pub async fn get_product(
    State(st): State<AppState>,
    _u: SyncUser,
    Path(barcode): Path<String>,
) -> ApiResult<Json<Value>> {
    get_product_inner(st, barcode).await
}

pub async fn get_photo(
    State(st): State<AppState>,
    _u: SyncUser,
    Path((barcode, role)): Path<(String, String)>,
) -> ApiResult<Response> {
    check_bc(&barcode)?;
    check_role(&role)?;
    let data = &st.cfg.data;
    let mut p = gs1::photo_file(data, &barcode, &role);
    if p.is_none() {
        if let Some(eq) = gs1::gs1_equivalent(&barcode) {
            p = gs1::photo_file(data, &eq, &role);
        }
    }
    let Some(p) = p else {
        return Err(ApiError::detail(404, "photo not found"));
    };
    photo_response(p).await
}

enum PutOutcome {
    NoProduct,
    SlotFilled,
    Stored(String),
}

pub async fn put_photo(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    Path((barcode, role)): Path<(String, String)>,
    headers: HeaderMap,
    body: Body,
) -> ApiResult<Response> {
    check_bc(&barcode)?;
    check_role(&role)?;
    rate_check(&st, &u.id, "", RATE_LIMIT)?;
    let bytes = read_photo_body(&headers, body).await?;
    let Some(mime) = sniff_image(&bytes) else {
        return Err(not_an_image());
    };
    let data = st.cfg.data.clone();
    let uid = u.id.clone();
    let role2 = role.clone();
    let out = st
        .db
        .write(move |c| {
            let bc = resolve_barcode(c, &barcode)?;
            let state: Option<Option<String>> = c
                .prepare_cached("SELECT analysis_state FROM products WHERE barcode=?")?
                .query_row([&bc], |r| r.get(0))
                .optional()?;
            let Some(state) = state else { return Ok(PutOutcome::NoProduct) };
            let needs_photo = state.as_deref() == Some("needs_photo");
            if needs_photo && gs1::photo_file(&data, &bc, &role2).is_some() {
                // the server asked for a better photo: ONE replacement, then back to 'processing'; not counted
                store_photo(&data, &bc, &role2, &bytes, mime, true)?;
                c.prepare_cached(
                    "UPDATE products SET analysis_state='processing', analysis_note=NULL, updated_at=? WHERE barcode=?",
                )?
                .execute(params![now_iso(), bc])?;
            } else {
                if !store_photo(&data, &bc, &role2, &bytes, mime, false)? {
                    return Ok(PutOutcome::SlotFilled);
                }
                if needs_photo {
                    c.prepare_cached(
                        "UPDATE products SET analysis_state='processing', analysis_note=NULL, updated_at=? \
                         WHERE barcode=?",
                    )?
                    .execute(params![now_iso(), bc])?;
                } else {
                    auto_state(c, &bc, true)?;
                }
                bump(c, &uid, &now_iso(), 0, 1)?;
            }
            Ok(PutOutcome::Stored(bc))
        })
        .await?;
    match out {
        PutOutcome::NoProduct => Err(ApiError::json(
            404,
            json!({"accepted": false, "reason": "no_product"}),
        )),
        PutOutcome::SlotFilled => {
            Ok(Json(json!({"accepted": false, "reason": "slot_filled"})).into_response())
        }
        PutOutcome::Stored(bc) => {
            st.photo_stored(&bc, &role);
            Ok(Json(json!({"accepted": true, "reason": null})).into_response())
        }
    }
}

// -------------------------------------------------------------------------------------------- admin routes
#[derive(Deserialize, Default)]
pub struct SearchQ {
    #[serde(default)]
    query: Option<String>,
    #[serde(default)]
    limit: Option<i64>,
    #[serde(default)]
    offset: Option<i64>,
    #[serde(default)]
    state: Option<String>,
}

fn total_count_response(rows: Vec<Value>, total: i64) -> Response {
    let mut r = Json(Value::Array(rows)).into_response();
    if let Ok(v) = HeaderValue::from_str(&total.to_string()) {
        r.headers_mut().insert("x-total-count", v);
    }
    r
}

/// state= none|processing|needs_photo|ready (stored state) or awaiting (has photos, no nutrition).
pub async fn admin_search(State(st): State<AppState>, Q(q): Q<SearchQ>) -> ApiResult<Response> {
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let offset = q.offset.unwrap_or(0).max(0);
    let state = crate::common::py_strip(q.state.as_deref().unwrap_or("")).to_string();
    if !state.is_empty() && state != "awaiting" && !STATES.contains(&state.as_str()) {
        return Err(ApiError::detail(
            400,
            format!("state must be one of: {}, awaiting", STATES.join(", ")),
        ));
    }
    let mut wh: Vec<String> = Vec::new();
    let mut args: Vec<rusqlite::types::Value> = Vec::new();
    let s = crate::common::py_strip(q.query.as_deref().unwrap_or("")).to_string();
    if !s.is_empty() {
        let l = like(&s);
        wh.push(
            "(barcode LIKE ? ESCAPE '!' OR name LIKE ? ESCAPE '!' OR brand LIKE ? ESCAPE '!' OR name_te LIKE ? ESCAPE '!')"
                .into(),
        );
        for _ in 0..4 {
            args.push(l.clone().into());
        }
    }
    if STATES.contains(&state.as_str()) {
        wh.push("analysis_state=?".into());
        args.push(state.clone().into());
    } else if state == "awaiting" {
        wh.push(
            NUTRIENT_COLS
                .iter()
                .map(|c| format!("{c} IS NULL"))
                .collect::<Vec<_>>()
                .join(" AND "),
        );
    }
    let qs = format!(
        "FROM products{}",
        if wh.is_empty() {
            String::new()
        } else {
            format!(" WHERE {}", wh.join(" AND "))
        }
    );
    let order = " ORDER BY updated_at DESC, barcode";
    let data = st.cfg.data.clone();
    let (rows, total) = st
        .db
        .read(move |c| {
            if state == "awaiting" {
                let mut stmt = c.prepare(&format!("SELECT * {qs}{order}"))?;
                let all: Vec<Map<String, Value>> = stmt
                    .query_map(rusqlite::params_from_iter(args), row_map)?
                    .collect::<Result<_, _>>()?;
                let all: Vec<Map<String, Value>> = all
                    .into_iter()
                    .filter(|r| {
                        let bc = r.get("barcode").and_then(|v| v.as_str()).unwrap_or("");
                        nutrition_empty(r) && has_any_photo(&data, bc)
                    })
                    .collect();
                let total = all.len() as i64;
                let page: Vec<Map<String, Value>> = all
                    .into_iter()
                    .skip(offset as usize)
                    .take(limit as usize)
                    .collect();
                Ok((page, total))
            } else {
                let total: i64 = c
                    .prepare(&format!("SELECT COUNT(*) {qs}"))?
                    .query_row(rusqlite::params_from_iter(args.clone()), |r| r.get(0))?;
                let mut a = args;
                a.push(limit.into());
                a.push(offset.into());
                let mut stmt = c.prepare(&format!("SELECT * {qs}{order} LIMIT ? OFFSET ?"))?;
                let page: Vec<Map<String, Value>> = stmt
                    .query_map(rusqlite::params_from_iter(a), row_map)?
                    .collect::<Result<_, _>>()?;
                Ok((page, total))
            }
        })
        .await?;
    let data = &st.cfg.data;
    let out: Vec<Value> = rows
        .iter()
        .map(|r| {
            let bc = r.get("barcode").and_then(|v| v.as_str()).unwrap_or("");
            product_dict(r, photo_flags(data, bc), true)
        })
        .collect();
    Ok(total_count_response(out, total))
}

/// Totals only. states = stored analysis_state counts; awaiting_analysis = has photos, no nutrition.
pub async fn admin_stats(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    let data = st.cfg.data.clone();
    let v = st
        .db
        .read(move |c| {
            let nut = NUTRIENT_COLS.iter().map(|c| format!("{c} IS NULL")).collect::<Vec<_>>().join(" AND ");
            let n: i64 = c.query_row("SELECT COUNT(*) FROM products", [], |r| r.get(0))?;
            let wn: i64 = c.query_row(&format!("SELECT COUNT(*) FROM products WHERE NOT ({nut})"), [], |r| r.get(0))?;
            let wi: i64 = c.query_row(
                "SELECT COUNT(*) FROM products WHERE ingredients_text IS NOT NULL AND ingredients_text != ''",
                [],
                |r| r.get(0),
            )?;
            let mut states = Map::new();
            for s in STATES {
                states.insert(s.into(), json!(0));
            }
            {
                let mut stmt = c.prepare("SELECT analysis_state, COUNT(*) FROM products GROUP BY analysis_state")?;
                let rows = stmt.query_map([], |r| Ok((r.get::<_, Option<String>>(0)?, r.get::<_, i64>(1)?)))?;
                for row in rows {
                    let (s, k) = row?;
                    if let Some(s) = s {
                        if states.contains_key(&s) {
                            states.insert(s, json!(k));
                        }
                    }
                }
            }
            let mut stmt = c.prepare(&format!("SELECT barcode FROM products WHERE {nut}"))?;
            let bcs: Vec<String> = stmt.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
            let aw = bcs.iter().filter(|b| has_any_photo(&data, b)).count();
            Ok(json!({"products": n, "with_nutrition": wn, "with_ingredients": wi, "photos": count_photos(&data),
                      "states": states, "awaiting_analysis": aw}))
        })
        .await?;
    Ok(Json(v))
}

pub async fn admin_get_inner(st: AppState, barcode: String) -> ApiResult<Json<Value>> {
    check_bc(&barcode)?;
    let data = st.cfg.data.clone();
    let r = st
        .db
        .read(move |c| {
            Ok(select_product(c, &barcode)?
                .map(|r| product_dict(&r, photo_flags(&data, &barcode), true)))
        })
        .await?;
    r.map(Json)
        .ok_or_else(|| ApiError::detail(404, "product not found"))
}

pub async fn admin_get(
    State(st): State<AppState>,
    Path(barcode): Path<String>,
) -> ApiResult<Json<Value>> {
    admin_get_inner(st, barcode).await
}

/// product_rules `admin_update`: the new row, None when missing; rule violations -> 400.
fn admin_update(
    c: &Connection,
    bc: &str,
    mut upd: Map<String, Value>,
    ts: &str,
    has_photos: bool,
) -> ApiResult<Option<Map<String, Value>>> {
    let Some(cur) = select_product(c, bc)? else {
        return Ok(None);
    };
    let after_empty = NUTRIENT_COLS.iter().all(|k| match upd.get(*k) {
        Some(v) => v.is_null(),
        None => cur.get(*k).map(|v| v.is_null()).unwrap_or(true),
    });
    if upd.contains_key("name") && !crate::common::truthy(upd.get("name")) {
        return Err(ApiError::detail(400, "name cannot be empty"));
    }
    let cur_state = cur
        .get("analysis_state")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if let Some(stv) = upd
        .get("analysis_state")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string())
    {
        if stv == "needs_photo" {
            let note = if upd.contains_key("analysis_note") {
                upd.get("analysis_note").cloned()
            } else if cur_state == "needs_photo" {
                cur.get("analysis_note").cloned()
            } else {
                None
            };
            if !crate::common::truthy(note.as_ref()) {
                return Err(ApiError::detail(
                    400,
                    "needs_photo requires analysis_note (the reason shown to the user)",
                ));
            }
            upd.insert("analysis_note".into(), note.unwrap_or(Value::Null));
        } else {
            if stv == "ready" {
                if after_empty {
                    return Err(ApiError::detail(
                        400,
                        "cannot mark ready: the product has no nutrition values",
                    ));
                }
                upd.insert("analysed_at".into(), json!(ts));
            }
            if !upd.contains_key("analysis_note") {
                upd.insert("analysis_note".into(), Value::Null);
            }
        }
    } else if cur_state == "none" && has_photos && after_empty {
        upd.insert("analysis_state".into(), json!("processing"));
    }
    if !upd.is_empty() {
        let sets: Vec<String> = upd.keys().map(|k| format!("{k}=?")).collect();
        let mut vals: Vec<rusqlite::types::Value> = upd.values().map(sqlv).collect();
        vals.push(ts.to_string().into());
        vals.push(bc.to_string().into());
        c.execute(
            &format!(
                "UPDATE products SET {}, updated_at=? WHERE barcode=?",
                sets.join(",")
            ),
            rusqlite::params_from_iter(vals),
        )?;
    }
    select_product(c, bc)
}

pub async fn admin_edit_inner(
    st: AppState,
    barcode: String,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    check_bc(&barcode)?;
    let Some(body) = parse_json(&body) else {
        return Err(ApiError::detail(400, "body must be JSON"));
    };
    let upd = rules::clean_product(&body, true, true).map_err(|e| ApiError::detail(400, e))?;
    if upd.contains_key("name") && !crate::common::truthy(upd.get("name")) {
        return Err(ApiError::detail(400, "name cannot be empty"));
    }
    let data = st.cfg.data.clone();
    let ts = now_iso();
    let r = st
        .db
        .write(move |c| {
            let has = has_any_photo(&data, &barcode);
            Ok(admin_update(c, &barcode, upd, &ts, has)?
                .map(|r| product_dict(&r, photo_flags(&data, &barcode), true)))
        })
        .await?;
    r.map(Json)
        .ok_or_else(|| ApiError::detail(404, "product not found"))
}

pub async fn admin_edit(
    State(st): State<AppState>,
    Path(barcode): Path<String>,
    body: Bytes,
) -> ApiResult<Json<Value>> {
    admin_edit_inner(st, barcode, body).await
}

pub async fn admin_delete_inner(st: AppState, barcode: String) -> ApiResult<Json<Value>> {
    check_bc(&barcode)?;
    let data = st.cfg.data.clone();
    let n = st
        .db
        .write(move |c| {
            let n = c
                .prepare_cached("DELETE FROM products WHERE barcode=?")?
                .execute([&barcode])?;
            for role in ROLES {
                remove_photo(&data, &barcode, role);
            }
            let d = gs1::products_dir(&data).join(&barcode);
            for name in ["label.json", "cutout.webp", "clean.webp"] {
                let _ = std::fs::remove_file(d.join(name));
            }
            let _ = std::fs::remove_dir(&d);
            Ok(n)
        })
        .await?;
    if n == 0 {
        return Err(ApiError::detail(404, "product not found"));
    }
    Ok(Json(json!({"ok": true})))
}

pub async fn admin_delete(
    State(st): State<AppState>,
    Path(barcode): Path<String>,
) -> ApiResult<Json<Value>> {
    admin_delete_inner(st, barcode).await
}

pub async fn admin_get_photo(
    State(st): State<AppState>,
    Path((barcode, role)): Path<(String, String)>,
) -> ApiResult<Response> {
    check_bc(&barcode)?;
    check_role(&role)?;
    let Some(p) = gs1::photo_file(&st.cfg.data, &barcode, &role) else {
        return Err(ApiError::detail(404, "photo not found"));
    };
    photo_response(p).await
}

pub async fn admin_put_photo(
    State(st): State<AppState>,
    Path((barcode, role)): Path<(String, String)>,
    headers: HeaderMap,
    body: Body,
) -> ApiResult<Response> {
    check_bc(&barcode)?;
    check_role(&role)?;
    let bytes = read_photo_body(&headers, body).await?;
    let Some(mime) = sniff_image(&bytes) else {
        return Err(not_an_image());
    };
    let data = st.cfg.data.clone();
    let (bc, role2) = (barcode.clone(), role.clone());
    let ok = st
        .db
        .write(move |c| {
            if !exists(c, &bc)? {
                return Ok(false);
            }
            store_photo(&data, &bc, &role2, &bytes, mime, true)?;
            c.prepare_cached("UPDATE products SET updated_at=? WHERE barcode=?")?
                .execute(params![now_iso(), bc])?;
            auto_state(c, &bc, true)?;
            Ok(true)
        })
        .await?;
    if !ok {
        return Err(ApiError::json(
            404,
            json!({"accepted": false, "reason": "no_product"}),
        ));
    }
    st.photo_stored(&barcode, &role);
    Ok(Json(json!({"accepted": true, "reason": null})).into_response())
}

pub async fn admin_delete_photo(
    State(st): State<AppState>,
    Path((barcode, role)): Path<(String, String)>,
) -> ApiResult<Json<Value>> {
    check_bc(&barcode)?;
    check_role(&role)?;
    let data = st.cfg.data.clone();
    // under the write lock like Python (`with lock:`), no transaction work
    let n = st
        .db
        .write(move |_c| Ok(remove_photo(&data, &barcode, &role)))
        .await?;
    if !n {
        return Err(ApiError::detail(404, "photo not found"));
    }
    Ok(Json(json!({"ok": true})))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sniff() {
        assert_eq!(sniff_image(b"\xff\xd8\xff\xe0abc"), Some("image/jpeg"));
        assert_eq!(sniff_image(b"\x89PNG\r\n\x1a\n...."), Some("image/png"));
        assert_eq!(sniff_image(b"RIFF\0\0\0\0WEBPVP8 "), Some("image/webp"));
        assert_eq!(sniff_image(b"not an image"), None);
        assert_eq!(sniff_image(b""), None);
    }
}
