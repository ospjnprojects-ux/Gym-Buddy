//! The end-to-end encrypted vault (SPEC 8, Python vault.py): opaque items with a per-user monotonic seq, the change
//! feed, stats, purge, and resumable media (`.<id>.part`, resume offset = its size). The server never looks inside a
//! blob; ids are never logged.
use crate::common::{
    b64_out, decode_blob, is_part_name, sweep_dir, user_dir, valid_vault_id, vault_dir,
};
use axum::body::Body;
use axum::extract::Request;
use futures_util::StreamExt;
use gb_core::prelude::*;
use http::{HeaderMap, Method};
use parking_lot::Mutex;
use rusqlite::Connection;
use std::collections::{HashMap, HashSet};
use std::path::{Path as FsPath, PathBuf};
use std::sync::OnceLock;
use tokio::io::AsyncWriteExt;

pub const MAX_ITEMS: usize = 100;
pub const MAX_ITEM_BYTES: usize = 1024 * 1024;
pub const MEDIA_MAX: u64 = 256 * 1024 * 1024;
pub const CHANGES_BYTE_CAP: i64 = 8 * 1024 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/vault/items", put(put_items))
        .route("/api/vault/changes", get(changes))
        .route("/api/vault/stats", get(stats))
        .route("/api/vault", delete(purge_vault))
        .route(
            "/api/vault/media/:mid",
            put(put_media).get(get_media).delete(delete_media),
        )
}

// ------------------------------------------------------------------------------------------------ helpers
pub fn item_bytes(c: &Connection, uid: &str) -> ApiResult<i64> {
    Ok(
        c.prepare_cached("SELECT COALESCE(SUM(size),0) FROM vault_items WHERE user_id=?")?
            .query_row([uid], |r| r.get(0))?,
    )
}

pub fn media_bytes(c: &Connection, uid: &str, exclude: Option<&str>) -> ApiResult<i64> {
    Ok(match exclude {
        Some(x) => c
            .prepare_cached(
                "SELECT COALESCE(SUM(bytes),0) FROM vault_media WHERE user_id=? AND id!=?",
            )?
            .query_row(params![uid, x], |r| r.get(0))?,
        None => c
            .prepare_cached("SELECT COALESCE(SUM(bytes),0) FROM vault_media WHERE user_id=?")?
            .query_row([uid], |r| r.get(0))?,
    })
}

/// Bytes of the user's partial uploads (blocking; directory listing).
pub fn partial_bytes(vdir: &FsPath, uid: &str, exclude: Option<&str>) -> u64 {
    let Ok(d) = user_dir(vdir, uid) else { return 0 };
    let Ok(rd) = std::fs::read_dir(d) else {
        return 0;
    };
    let skip = exclude.map(|x| format!(".{x}.part"));
    let mut n = 0;
    for e in rd.flatten() {
        let name = e.file_name();
        let Some(name) = name.to_str() else { continue };
        if !is_part_name(name) || skip.as_deref() == Some(name) {
            continue;
        }
        if let Ok(m) = e.metadata() {
            if m.is_file() {
                n += m.len();
            }
        }
    }
    n
}

pub fn used_bytes(
    c: &Connection,
    vdir: &FsPath,
    uid: &str,
    exclude_media: Option<&str>,
) -> ApiResult<u64> {
    let db = item_bytes(c, uid)? + media_bytes(c, uid, exclude_media)?;
    Ok(db.max(0) as u64 + partial_bytes(vdir, uid, exclude_media))
}

/// `{items, bytes, media_bytes, media_files, last_seq, last_upload_at}` (numbers only).
pub fn stats_for(c: &Connection, uid: &str) -> ApiResult<Map<String, Value>> {
    let meta: Option<(i64, Option<String>)> = c
        .prepare_cached("SELECT last_seq, last_upload_at FROM vault_meta WHERE user_id=?")?
        .query_row([uid], |r| {
            Ok((
                r.get::<_, Option<i64>>(0)?.unwrap_or(0),
                r.get::<_, Option<String>>(1)?,
            ))
        })
        .optional()?;
    let n: i64 = c
        .prepare_cached("SELECT COUNT(*) FROM vault_items WHERE user_id=?")?
        .query_row([uid], |r| r.get(0))?;
    let mf: i64 = c
        .prepare_cached("SELECT COUNT(*) FROM vault_media WHERE user_id=?")?
        .query_row([uid], |r| r.get(0))?;
    let mut m = Map::new();
    m.insert("items".into(), json!(n));
    m.insert("bytes".into(), json!(item_bytes(c, uid)?));
    m.insert("media_bytes".into(), json!(media_bytes(c, uid, None)?));
    m.insert("media_files".into(), json!(mf));
    m.insert(
        "last_seq".into(),
        json!(meta.as_ref().map(|x| x.0).unwrap_or(0)),
    );
    m.insert("last_upload_at".into(), json!(meta.and_then(|x| x.1)));
    Ok(m)
}

/// Delete every vault item and media file of a user; `last_seq` is kept so seq never goes backwards.
/// Inside the caller's write transaction.
pub fn purge_user(c: &Connection, vdir: &FsPath, uid: &str) -> ApiResult<Value> {
    let ni = c
        .prepare_cached("DELETE FROM vault_items WHERE user_id=?")?
        .execute([uid])?;
    let nm = c
        .prepare_cached("DELETE FROM vault_media WHERE user_id=?")?
        .execute([uid])?;
    if let Ok(d) = user_dir(vdir, uid) {
        let _ = std::fs::remove_dir_all(d);
    }
    Ok(json!({"deleted_items": ni, "deleted_media": nm}))
}

fn verr(status: u16, code: &str, msg: &str) -> ApiError {
    ApiError::coded(status, code, msg)
}

fn quota_full(quota: u64, used: u64) -> ApiError {
    verr(
        507,
        "quota_exceeded",
        "your backup storage quota on this server is full",
    )
    .with("quota", quota)
    .with("used", used)
}

// -------------------------------------------------------------------------------------------------- items
#[derive(Deserialize)]
struct ItemIn {
    id: String,
    blob: String,
}

#[derive(Deserialize)]
struct ItemsBody {
    items: Vec<ItemIn>,
}

async fn put_items(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    JsonBody(body): JsonBody<ItemsBody>,
) -> ApiResult<Json<Value>> {
    if body.items.len() > MAX_ITEMS {
        return Err(verr(
            413,
            "too_many_items",
            &format!("at most {MAX_ITEMS} items per request"),
        )
        .with("limit", MAX_ITEMS));
    }
    let mut order: Vec<(String, Vec<u8>)> = Vec::with_capacity(body.items.len());
    for it in body.items {
        if !valid_vault_id(&it.id) {
            return Err(verr(
                400,
                "bad_id",
                "item id must be 8-128 characters of A-Z a-z 0-9 _ -",
            ));
        }
        let raw = match decode_blob(&it.blob) {
            Some(r) if !r.is_empty() => r,
            _ => return Err(verr(400, "bad_blob", "blob must be non-empty base64")),
        };
        if raw.len() > MAX_ITEM_BYTES {
            return Err(verr(
                413,
                "item_too_large",
                &format!("one item may be at most {MAX_ITEM_BYTES} bytes"),
            )
            .with("limit", MAX_ITEM_BYTES));
        }
        order.push((it.id, raw));
    }
    let uid = u.id;
    let vdir = vault_dir(&st);
    let quota = st.cfg.vault_quota;
    let n_items = order.len();
    let out = st
        .db
        .write(move |tx| {
            let mut seq: i64 = tx
                .prepare_cached("SELECT last_seq FROM vault_meta WHERE user_id=?")?
                .query_row([&uid], |r| r.get::<_, Option<i64>>(0))
                .optional()?
                .flatten()
                .unwrap_or(0);
            if order.is_empty() {
                return Ok(json!({"accepted": 0, "seq_max": seq}));
            }
            // last write wins inside one request: the final size per id decides the quota delta
            let mut fin: HashMap<&str, usize> = HashMap::new();
            for (id, raw) in &order {
                fin.insert(id.as_str(), raw.len());
            }
            let mut old: i64 = 0;
            for id in fin.keys() {
                let s: Option<Option<i64>> = tx
                    .prepare_cached("SELECT size FROM vault_items WHERE user_id=? AND item_id=?")?
                    .query_row(params![uid, id], |r| r.get(0))
                    .optional()?;
                old += s.flatten().unwrap_or(0);
            }
            let delta = fin.values().map(|n| *n as i64).sum::<i64>() - old;
            if delta > 0 {
                let used = used_bytes(tx, &vdir, &uid, None)?;
                if used + delta as u64 > quota {
                    return Err(quota_full(quota, used));
                }
            }
            let now = now_iso();
            {
                let mut ins = tx.prepare_cached(
                    "INSERT INTO vault_items(user_id,item_id,seq,size,received_at,blob) VALUES(?,?,?,?,?,?) \
                     ON CONFLICT(user_id,item_id) DO UPDATE SET seq=excluded.seq, size=excluded.size, \
                     received_at=excluded.received_at, blob=excluded.blob",
                )?;
                for (id, raw) in &order {
                    seq += 1;
                    ins.execute(params![uid, id, seq, raw.len() as i64, now, raw])?;
                }
            }
            tx.prepare_cached(
                "INSERT INTO vault_meta(user_id,last_seq,last_upload_at) VALUES(?,?,?) \
                 ON CONFLICT(user_id) DO UPDATE SET last_seq=excluded.last_seq, last_upload_at=excluded.last_upload_at",
            )?
            .execute(params![uid, seq, now])?;
            Ok(json!({"accepted": n_items, "seq_max": seq}))
        })
        .await?;
    Ok(Json(out))
}

#[derive(Deserialize)]
struct ChangesQ {
    since: Option<i64>,
    limit: Option<i64>,
}

async fn changes(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    Q(q): Q<ChangesQ>,
) -> ApiResult<Json<Value>> {
    let since = q.since.unwrap_or(0).max(0);
    let limit = q.limit.unwrap_or(200).clamp(1, 200);
    let uid = u.id;
    let out = st
        .db
        .read(move |c| {
            let mut stmt = c.prepare_cached(
                "SELECT item_id, seq, length(blob) AS n, blob FROM vault_items WHERE user_id=? AND seq>? ORDER BY seq LIMIT ?",
            )?;
            let mut rows = stmt.query(params![uid, since, limit + 1])?;
            let (mut out, mut total, mut more, mut i) = (Vec::new(), 0i64, false, 0i64);
            let mut last = since;
            while let Some(r) = rows.next()? {
                let n = r.i("n")?;
                if i >= limit || (!out.is_empty() && total + n > CHANGES_BYTE_CAP) {
                    more = true;
                    break;
                }
                i += 1;
                total += n;
                let seq = r.i("seq")?;
                let blob: Vec<u8> = r.get::<_, Option<Vec<u8>>>("blob")?.unwrap_or_default();
                out.push(json!({"id": r.s("item_id")?, "seq": seq, "blob": b64_out(&blob)}));
                last = seq;
            }
            Ok(json!({"items": out, "next_seq": last, "more": more}))
        })
        .await?;
    Ok(Json(out))
}

async fn stats(State(st): State<AppState>, VaultUser(u): VaultUser) -> ApiResult<Json<Value>> {
    let uid = u.id;
    let s = st.db.read(move |c| stats_for(c, &uid)).await?;
    Ok(Json(
        json!({"items": s["items"], "bytes": s["bytes"], "media_bytes": s["media_bytes"],
                   "last_seq": s["last_seq"], "last_upload_at": s["last_upload_at"], "quota": st.cfg.vault_quota}),
    ))
}

async fn purge_vault(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    req: Request,
) -> ApiResult<Json<Value>> {
    let bytes = gb_core::extract::read_body(req).await?;
    let ok = crate::common::json_object(&bytes).and_then(|m| {
        m.get("confirm")
            .and_then(|v| v.as_str())
            .map(|s| s == "PURGE")
    });
    if ok != Some(true) {
        return Err(verr(
            400,
            "confirm_required",
            "send {\"confirm\": \"PURGE\"} to delete your whole vault",
        ));
    }
    let (uid, vdir) = (u.id, vault_dir(&st));
    let res = st.db.write(move |tx| purge_user(tx, &vdir, &uid)).await?;
    let mut m = Map::new();
    m.insert("ok".into(), json!(true));
    if let Value::Object(r) = res {
        m.extend(r);
    }
    Ok(Json(Value::Object(m)))
}

// -------------------------------------------------------------------------------------------------- media
/// Uploads in flight (user id, media id): a second concurrent upload of the same file gets 409 busy.
fn inflight() -> &'static Mutex<HashSet<(String, String)>> {
    static S: OnceLock<Mutex<HashSet<(String, String)>>> = OnceLock::new();
    S.get_or_init(|| Mutex::new(HashSet::new()))
}

struct Inflight((String, String));

impl Drop for Inflight {
    fn drop(&mut self) {
        inflight().lock().remove(&self.0);
    }
}

fn bad_id() -> ApiError {
    verr(
        400,
        "bad_id",
        "media id must be 8-128 characters of A-Z a-z 0-9 _ -",
    )
}

/// `\s*bytes\s+(\d+)-(\d+)/(\d+)\s*` -> (start, end, total); numbers saturate instead of overflowing.
fn parse_content_range(s: &str) -> Option<(u64, u64, u64)> {
    let s = s.trim();
    let rest = s.strip_prefix("bytes")?;
    if !rest.starts_with(|c: char| c.is_whitespace()) {
        return None;
    }
    let rest = rest.trim_start();
    let (a, rest) = rest.split_once('-')?;
    let (b, t) = rest.split_once('/')?;
    fn num(x: &str) -> Option<u64> {
        if x.is_empty() || !x.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        Some(x.parse::<u64>().unwrap_or(u64::MAX))
    }
    Some((num(a)?, num(b)?, num(t)?))
}

/// Python `cl and cl.isdigit()` -> int(cl).
fn header_digits(h: &HeaderMap, name: http::header::HeaderName) -> Option<u64> {
    let s = h.get(name)?.to_str().ok()?;
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(s.parse::<u64>().unwrap_or(u64::MAX))
}

fn part_path(dir: &FsPath, mid: &str) -> PathBuf {
    dir.join(format!(".{mid}.part"))
}

fn truncate_to(path: &FsPath, len: u64) {
    if let Ok(f) = std::fs::OpenOptions::new().write(true).open(path) {
        let _ = f.set_len(len);
    }
}

async fn put_media(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    Path(mid): Path<String>,
    headers: HeaderMap,
    body: Body,
) -> ApiResult<Json<Value>> {
    if !valid_vault_id(&mid) {
        return Err(bad_id());
    }
    let uid = u.id;
    let cl = header_digits(&headers, http::header::CONTENT_LENGTH);
    let cr = headers
        .get(http::header::CONTENT_RANGE)
        .map(|v| v.to_str().unwrap_or("\u{0}").to_string());
    let (start, end, total) = match cr.as_deref().filter(|s| !s.is_empty()) {
        Some(cr) => {
            let Some((s, e, t)) = parse_content_range(cr) else {
                return Err(verr(
                    400,
                    "bad_range",
                    "Content-Range must look like 'bytes 0-65535/200000'",
                ));
            };
            if s > e || e >= t {
                return Err(verr(400, "bad_range", "Content-Range is inconsistent"));
            }
            (s, e, t)
        }
        None => match cl {
            Some(n) if n > 0 => (0, n - 1, n),
            _ => {
                return Err(verr(
                    400,
                    "length_required",
                    "send Content-Length (or a Content-Range)",
                ))
            }
        },
    };
    if total > MEDIA_MAX {
        return Err(verr(
            413,
            "too_large",
            &format!("one media file may be at most {MEDIA_MAX} bytes"),
        )
        .with("limit", MEDIA_MAX));
    }
    let want = end - start + 1;
    if cl.map(|n| n != want).unwrap_or(false) {
        return Err(verr(
            400,
            "length_mismatch",
            "body length does not match the range",
        ));
    }
    let vdir = vault_dir(&st);
    let quota = st.cfg.vault_quota;
    let (u2, m2, v2) = (uid.clone(), mid.clone(), vdir.clone());
    let used = st
        .db
        .read(move |c| used_bytes(c, &v2, &u2, Some(&m2)))
        .await?;
    if used.saturating_add(total) > quota {
        return Err(quota_full(quota, used));
    }
    let key = (uid.clone(), mid.clone());
    {
        let mut s = inflight().lock();
        if s.contains(&key) {
            return Err(verr(409, "busy", "another upload of this file is running"));
        }
        s.insert(key.clone());
    }
    let _guard = Inflight(key);
    let dir = user_dir(&vdir, &uid)?;
    let part = part_path(&dir, &mid);
    let (d2, p2) = (dir.clone(), part.clone());
    let have = tokio::task::spawn_blocking(move || -> std::io::Result<u64> {
        std::fs::create_dir_all(&d2)?;
        sweep_dir(&d2);
        Ok(std::fs::metadata(&p2)
            .ok()
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .unwrap_or(0))
    })
    .await??;
    if start != 0 && start != have {
        return Err(
            verr(409, "offset_mismatch", "resume at the 'received' offset").with("received", have),
        );
    }
    let n = match write_chunk(&part, start, want, body).await {
        Ok(n) => n,
        Err(e) => {
            let p = part.clone();
            let _ = tokio::task::spawn_blocking(move || truncate_to(&p, start)).await;
            return Err(e);
        }
    };
    if n != want {
        // a wrong-length chunk is thrown away; the earlier bytes stay
        let p = part.clone();
        let _ = tokio::task::spawn_blocking(move || truncate_to(&p, start)).await;
        return Err(verr(
            400,
            "length_mismatch",
            "body length does not match the range",
        )
        .with("received", start));
    }
    if end + 1 < total {
        return Ok(Json(
            json!({"ok": true, "received": end + 1, "complete": false}),
        ));
    }
    let size = tokio::fs::metadata(&part).await?.len();
    if size != total {
        return Err(verr(
            400,
            "length_mismatch",
            "assembled size differs from the declared total",
        ));
    }
    let dest = dir.join(&mid);
    let now = now_iso();
    st.db
        .write(move |tx| {
            std::fs::rename(&part, &dest)?;
            tx.prepare_cached(
                "INSERT INTO vault_media(user_id,id,bytes,created_at) VALUES(?,?,?,?) \
                 ON CONFLICT(user_id,id) DO UPDATE SET bytes=excluded.bytes, created_at=excluded.created_at",
            )?
            .execute(params![uid, mid, total as i64, now])?;
            Ok(())
        })
        .await?;
    Ok(Json(
        json!({"ok": true, "received": total, "complete": true, "bytes": total}),
    ))
}

/// Append (or start) the chunk; never writes more than `want` bytes. Returns the bytes received (stops counting
/// once past `want`).
async fn write_chunk(part: &FsPath, start: u64, want: u64, body: Body) -> ApiResult<u64> {
    let mut f = if start == 0 {
        tokio::fs::File::create(part).await?
    } else {
        tokio::fs::OpenOptions::new()
            .append(true)
            .open(part)
            .await?
    };
    let mut stream = body.into_data_stream();
    let mut n: u64 = 0;
    while let Some(chunk) = stream.next().await {
        // a read error = over the route cap (the middleware answers 413) or the client went away
        let chunk = chunk.map_err(|_| {
            verr(
                400,
                "length_mismatch",
                "body length does not match the range",
            )
            .with("received", start)
        })?;
        n += chunk.len() as u64;
        if n > want {
            break;
        }
        f.write_all(&chunk).await?;
    }
    f.flush().await?;
    Ok(n)
}

fn not_found() -> ApiError {
    verr(404, "not_found", "media not found")
}

async fn get_media(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    Path(mid): Path<String>,
    method: Method,
    headers: HeaderMap,
) -> ApiResult<Response> {
    if !valid_vault_id(&mid) {
        return Err(not_found());
    }
    let uid = u.id;
    let (u2, m2) = (uid.clone(), mid.clone());
    let row: Option<i64> = st
        .db
        .read(move |c| {
            Ok(
                c.prepare_cached("SELECT bytes FROM vault_media WHERE user_id=? AND id=?")?
                    .query_row(params![u2, m2], |r| r.get::<_, Option<i64>>(0))
                    .optional()?
                    .map(|x| x.unwrap_or(0)),
            )
        })
        .await?;
    let dir = user_dir(&vault_dir(&st), &uid)?;
    let head = method == Method::HEAD;
    if let Some(bytes) = row {
        let extra = vec![
            ("x-vault-complete", "1".to_string()),
            ("x-vault-received", bytes.to_string()),
        ];
        if let Some(r) = crate::media::serve(
            dir.join(&mid),
            &headers,
            "application/octet-stream",
            head,
            extra,
        )
        .await?
        {
            return Ok(r);
        }
    }
    if head {
        // resumable upload state; GET of a partial is a 404
        if let Ok(m) = tokio::fs::metadata(part_path(&dir, &mid)).await {
            if m.is_file() {
                let mut r = Response::new(Body::empty());
                let h = r.headers_mut();
                h.insert("x-vault-complete", http::HeaderValue::from_static("0"));
                if let Ok(v) = http::HeaderValue::from_str(&m.len().to_string()) {
                    h.insert("x-vault-received", v);
                }
                h.insert(
                    http::header::CACHE_CONTROL,
                    http::HeaderValue::from_static("private, no-store"),
                );
                h.insert(
                    http::header::CONTENT_LENGTH,
                    http::HeaderValue::from_static("0"),
                );
                return Ok(r);
            }
        }
    }
    Err(not_found())
}

async fn delete_media(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    Path(mid): Path<String>,
) -> ApiResult<Json<Value>> {
    if !valid_vault_id(&mid) {
        return Ok(Json(json!({"ok": true})));
    }
    let uid = u.id;
    let (u2, m2) = (uid.clone(), mid.clone());
    st.db
        .write(move |tx| {
            tx.prepare_cached("DELETE FROM vault_media WHERE user_id=? AND id=?")?
                .execute(params![u2, m2])?;
            Ok(())
        })
        .await?;
    let dir = user_dir(&vault_dir(&st), &uid)?;
    let _ = tokio::fs::remove_file(dir.join(&mid)).await;
    let _ = tokio::fs::remove_file(part_path(&dir, &mid)).await;
    Ok(Json(json!({"ok": true})))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn content_range() {
        assert_eq!(
            parse_content_range("bytes 0-999/3000"),
            Some((0, 999, 3000))
        );
        assert_eq!(parse_content_range("  bytes   1-2/3 "), Some((1, 2, 3)));
        assert_eq!(parse_content_range("bytes x-y/z"), None);
        assert_eq!(parse_content_range("bytes0-1/2"), None);
        assert_eq!(parse_content_range("bytes 0-1/"), None);
    }
}
