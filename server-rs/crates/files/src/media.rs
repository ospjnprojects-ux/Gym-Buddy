//! Feedback media (SPEC 7, Python media.py): streaming upload to `.<id>.<hex>.part` + atomic rename, ranged
//! download, idempotent delete, per-kind limits and a per-user quota enforced while streaming; admin reader.
use crate::common::{media_dir, user_dir, valid_media_id};
use axum::body::Body;
use futures_util::StreamExt;
use gb_core::files::{serve_file, valid_mime, ServeOpts};
use gb_core::prelude::*;
use http::{HeaderMap, Method, Uri};
use std::path::{Path as FsPath, PathBuf};
use tokio::io::AsyncWriteExt;

const MIB: u64 = 1024 * 1024;

fn kind_rule(kind: &str) -> Option<(u64, &'static str)> {
    match kind {
        "photo" => Some((8 * MIB, "image/")),
        "voice" => Some((15 * MIB, "audio/")),
        "video" => Some((80 * MIB, "video/")),
        _ => None,
    }
}

pub fn routes() -> Router<AppState> {
    Router::new().route(
        "/api/media/:mid",
        put(put_media).get(get_media).delete(delete_media),
    )
}

pub fn admin_routes() -> Router<AppState> {
    Router::new().route("/admin/media/:user_id/:mid", get(admin_media))
}

/// SUM(bytes) of feedback media (one user or all), optionally without one id.
pub fn total_bytes(
    c: &rusqlite::Connection,
    uid: Option<&str>,
    exclude: Option<&str>,
) -> ApiResult<i64> {
    let mut q = String::from("SELECT COALESCE(SUM(bytes),0) FROM media WHERE 1=1");
    let mut a: Vec<String> = Vec::new();
    if let Some(u) = uid {
        q.push_str(" AND user_id=?");
        a.push(u.to_string());
    }
    if let Some(x) = exclude {
        q.push_str(" AND id!=?");
        a.push(x.to_string());
    }
    Ok(c.prepare_cached(&q)?
        .query_row(rusqlite::params_from_iter(a.iter()), |r| r.get::<_, i64>(0))?)
}

fn too_large(kind: &str, limit: u64) -> ApiError {
    ApiError::plain(413, "too_large", format!("{kind} limit is {limit} bytes")).with("limit", limit)
}

fn over_quota(quota: u64, used: u64) -> ApiError {
    ApiError::plain(507, "quota_exceeded", "per-user media quota exceeded")
        .with("quota", quota)
        .with("used", used)
}

fn declared_len(h: &HeaderMap) -> Option<u64> {
    h.get(http::header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .map(|s| s.trim())
        .and_then(|s| {
            if !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()) {
                Some(s.parse::<u64>().unwrap_or(u64::MAX))
            } else {
                None
            }
        })
}

async fn put_media(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    Path(mid): Path<String>,
    uri: Uri,
    headers: HeaderMap,
    body: Body,
) -> ApiResult<Json<Value>> {
    let q = gb_core::extract::query_map(&uri);
    // KNOWN_ISSUES K7: the required `kind` is checked first (422), like FastAPI
    let Some(kind) = q.get("kind").cloned() else {
        return Err(ApiError::validation(
            vec![json!("query"), json!("kind")],
            "Field required",
            "missing",
        ));
    };
    if q.get("purpose").map(|s| s.as_str()) != Some("feedback") {
        return Err(ApiError::plain(
            403,
            "media_is_local_only",
            "media stays on the phone; only feedback attachments upload",
        ));
    }
    if !valid_media_id(&mid) {
        return Err(ApiError::plain(400, "bad_id", "media id must be uuid-like"));
    }
    let Some((limit, prefix)) = kind_rule(&kind) else {
        return Err(ApiError::plain(
            400,
            "bad_kind",
            "kind must be photo, voice or video",
        ));
    };
    let ct = headers
        .get(http::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    let mime = ct
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    if !valid_mime(&mime) || !mime.starts_with(prefix) {
        return Err(ApiError::plain(
            415,
            "bad_mime",
            format!("Content-Type for {kind} must start with {prefix}"),
        ));
    }
    let cl = declared_len(&headers);
    if cl.map(|n| n > limit).unwrap_or(false) {
        return Err(too_large(&kind, limit));
    }
    let uid = u.id.clone();
    let mid = mid.to_ascii_lowercase();
    let quota = st.cfg.media_quota;
    let (u2, m2) = (uid.clone(), mid.clone());
    let used = st
        .db
        .read(move |c| total_bytes(c, Some(&u2), Some(&m2)))
        .await?
        .max(0) as u64;
    if let Some(n) = cl {
        if used.saturating_add(n) > quota {
            return Err(over_quota(quota, used));
        }
    }
    let dir = user_dir(&media_dir(&st), &uid)?;
    tokio::fs::create_dir_all(&dir).await?;
    let dest = dir.join(&mid);
    let tmp = dir.join(format!(".{}.{}.part", mid, util::token_hex(4)));
    let res = receive(&tmp, body, &kind, limit, used, quota).await;
    let n = match res {
        Ok(n) => n,
        Err(e) => {
            let _ = tokio::fs::remove_file(&tmp).await;
            return Err(e);
        }
    };
    let (tmp2, now) = (tmp.clone(), now_iso());
    let mime2 = mime.clone();
    let r = st
        .db
        .write(move |tx| {
            // idempotent by id: the same id replaces the previous file
            std::fs::rename(&tmp2, &dest)?;
            tx.prepare_cached(
                "INSERT INTO media(user_id,id,kind,mime,bytes,created_at) VALUES(?,?,?,?,?,?) \
                 ON CONFLICT(user_id,id) DO UPDATE SET kind=excluded.kind, mime=excluded.mime, bytes=excluded.bytes",
            )?
            .execute(params![uid, mid, kind, mime2, n as i64, now])?;
            Ok(())
        })
        .await;
    let _ = tokio::fs::remove_file(&tmp).await;
    r?;
    Ok(Json(json!({"ok": true, "bytes": n})))
}

/// Stream the body into `tmp`, enforcing the kind limit and the quota chunk by chunk.
async fn receive(
    tmp: &FsPath,
    body: Body,
    kind: &str,
    limit: u64,
    used: u64,
    quota: u64,
) -> ApiResult<u64> {
    let mut f = tokio::fs::File::create(tmp).await?;
    let mut stream = body.into_data_stream();
    let mut n: u64 = 0;
    while let Some(chunk) = stream.next().await {
        // a read error = the body went over the route cap (the middleware answers 413) or the client left
        let chunk =
            chunk.map_err(|_| ApiError::plain(413, "too_large", "request body too large"))?;
        n += chunk.len() as u64;
        if n > limit {
            return Err(too_large(kind, limit));
        }
        if used + n > quota {
            return Err(over_quota(quota, used));
        }
        f.write_all(&chunk).await?;
    }
    f.flush().await?;
    drop(f);
    if n == 0 {
        return Err(ApiError::plain(400, "empty", "empty body"));
    }
    Ok(n)
}

fn not_found() -> ApiError {
    ApiError::detail(404, "media not found")
}

/// Serve a stored media file (stored mime, invalid -> octet-stream) with Range; None when the file is missing.
pub async fn serve(
    path: PathBuf,
    headers: &HeaderMap,
    mime: &str,
    head: bool,
    extra: Vec<(&'static str, String)>,
) -> ApiResult<Option<Response>> {
    let mime = mime.to_ascii_lowercase();
    let mime = if valid_mime(&mime) {
        mime
    } else {
        "application/octet-stream".to_string()
    };
    let mut ex: Vec<(&'static str, String)> = vec![
        ("x-content-type-options", "nosniff".into()),
        ("cache-control", "private, no-store".into()),
        (
            "content-security-policy",
            "default-src 'none'; sandbox".into(),
        ),
    ];
    ex.extend(extra);
    Ok(serve_file(
        &path,
        headers,
        ServeOpts {
            mime,
            head,
            extra: ex,
            validators: false,
            ranges: true,
        },
    )
    .await?)
}

async fn serve_own(
    st: &AppState,
    uid: String,
    mid: &str,
    method: &Method,
    headers: &HeaderMap,
) -> ApiResult<Response> {
    if !util::is_hex32(&uid) || !valid_media_id(mid) {
        return Err(not_found());
    }
    let mid = mid.to_ascii_lowercase();
    let (u2, m2) = (uid.clone(), mid.clone());
    let mime: Option<Option<String>> = st
        .db
        .read(move |c| {
            Ok(
                c.prepare_cached("SELECT mime FROM media WHERE user_id=? AND id=?")?
                    .query_row(params![u2, m2], |r| r.get::<_, Option<String>>(0))
                    .optional()?,
            )
        })
        .await?;
    let Some(mime) = mime else {
        return Err(not_found());
    };
    let path = user_dir(&media_dir(st), &uid)?.join(&mid);
    match serve(
        path,
        headers,
        mime.as_deref().unwrap_or(""),
        method == Method::HEAD,
        vec![],
    )
    .await?
    {
        Some(r) => Ok(r),
        None => Err(not_found()),
    }
}

async fn get_media(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    Path(mid): Path<String>,
    method: Method,
    headers: HeaderMap,
) -> ApiResult<Response> {
    serve_own(&st, u.id, &mid, &method, &headers).await
}

async fn delete_media(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    Path(mid): Path<String>,
) -> ApiResult<Json<Value>> {
    if !valid_media_id(&mid) {
        return Ok(Json(json!({"ok": true})));
    }
    let (uid, mid) = (u.id, mid.to_ascii_lowercase());
    let (u2, m2) = (uid.clone(), mid.clone());
    st.db
        .write(move |tx| {
            tx.prepare_cached("DELETE FROM media WHERE user_id=? AND id=?")?
                .execute(params![u2, m2])?;
            Ok(())
        })
        .await?;
    let path = user_dir(&media_dir(&st), &uid)?.join(&mid);
    let _ = tokio::fs::remove_file(path).await;
    Ok(Json(json!({"ok": true})))
}

async fn admin_media(
    State(st): State<AppState>,
    Path((user_id, mid)): Path<(String, String)>,
    method: Method,
    headers: HeaderMap,
) -> ApiResult<Response> {
    serve_own(&st, user_id, &mid, &method, &headers).await
}
