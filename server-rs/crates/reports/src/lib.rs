//! gb-reports: problem reports (`POST /api/diagnostics`) and label corrections (`POST /api/label-corrections`),
//! their /admin views and the functions /control mirrors (SPEC 16). Port of reports.py.
#![forbid(unsafe_code)]
// gb_core::ApiError is > 128 bytes: every ApiResult trips this lint (core design; reported to the lead).
#![allow(clippy::result_large_err)]
use axum::extract::Request;
use axum::http::HeaderMap;
use gb_core::prelude::*;
use gb_core::time::Ts;
use parking_lot::Mutex;
use std::sync::Arc;
use std::time::{Duration, Instant};

pub mod clean;
pub mod redact;
pub mod store;

use redact::Secrets;

pub const MAX_REPORTS: usize = 20;
pub const MAX_CORRECTIONS: usize = 10;
pub const DIAG_RATE: (usize, f64) = (20, 600.0);
pub const CORR_RATE: (usize, f64) = (20, 600.0);
pub const CONSENT_HEADER: &str = "x-gymbuddy-product-sharing";

/// Phone routes: /api/diagnostics, /api/label-corrections.
pub fn router() -> Router<AppState> {
    Router::new()
        .route("/api/diagnostics", post(post_diagnostics))
        .route("/api/label-corrections", post(post_label_corrections))
}

/// Admin routes (full paths): /admin/reports*, /admin/label-corrections*.
pub fn admin_router() -> Router<AppState> {
    Router::new()
        .route("/admin/reports", get(admin_reports))
        .route("/admin/reports/export", get(admin_reports_export))
        .route("/admin/reports/ack_all", post(admin_reports_ack_all))
        .route("/admin/reports/:rid", get(admin_report))
        .route("/admin/reports/:rid/ack", post(admin_report_ack))
        .route("/admin/label-corrections", get(admin_corrections))
        .route(
            "/admin/label-corrections/accuracy",
            get(admin_corrections_accuracy),
        )
}

fn now() -> Ts {
    gb_core::time::now()
}

/// `GET /admin/reports` body (also /control/reports).
pub async fn server_list(st: &AppState) -> ApiResult<Value> {
    let n = now();
    st.db
        .write(move |tx| {
            store::prune(tx, &n)?;
            store::list_view(tx, &n)
        })
        .await
}

/// `GET /admin/reports/{rid}` body; 404 `{"detail":"no such report"}`.
pub async fn server_detail(st: &AppState, rid: &str) -> ApiResult<Value> {
    let rid = rid.to_string();
    let n = now();
    st.db
        .read(move |c| store::detail(c, &rid, &n))
        .await?
        .ok_or_else(|| ApiError::detail(404, "no such report"))
}

/// `POST /admin/reports/{rid}/ack` -> `{"ok":true}`.
pub async fn server_ack(st: &AppState, rid: &str) -> ApiResult<Value> {
    let rid = rid.to_string();
    let n = now();
    let ok = st.db.write(move |tx| store::ack(tx, &rid, &n)).await?;
    if !ok {
        return Err(ApiError::detail(404, "no such report"));
    }
    st.logbook
        .emit("INFO", "system", "problem report group acknowledged");
    Ok(json!({"ok": true}))
}

/// `POST /admin/reports/ack_all` -> `{"ok":true,"acked":n}`.
pub async fn server_ack_all(st: &AppState) -> ApiResult<Value> {
    let n = now();
    let k = st.db.write(move |tx| store::ack_all(tx, &n)).await?;
    st.logbook.emit(
        "INFO",
        "system",
        &format!("problem reports acknowledged: {k} group(s)"),
    );
    Ok(json!({"ok": true, "acked": k}))
}

// ------------------------------------------------------------------------------------------------ known secrets
/// 60 s cache of this server's own host names + the admin token (`_known_secrets`).
#[derive(Default)]
struct SecretsCache(Mutex<Option<(Instant, Arc<Secrets>)>>);

async fn known_secrets(st: &AppState) -> Arc<Secrets> {
    let cache = match st.ext_get::<SecretsCache>() {
        Some(c) => c,
        None => {
            st.ext_set(Arc::new(SecretsCache::default()));
            st.ext_get::<SecretsCache>()
                .unwrap_or_else(|| Arc::new(SecretsCache::default()))
        }
    };
    if let Some((t, s)) = cache.0.lock().as_ref() {
        if t.elapsed() < Duration::from_secs(60) {
            return s.clone();
        }
    }
    let st2 = st.clone();
    // address detection may run a system command: keep it off the async workers
    let sec = tokio::task::spawn_blocking(move || {
        Secrets::new(&st2.own_host_names(), &st2.admin_token())
    })
    .await
    .unwrap_or_else(|_| Secrets::none());
    let sec = Arc::new(sec);
    *cache.0.lock() = Some((Instant::now(), sec.clone()));
    sec
}

// ------------------------------------------------------------------------------------------------ phone routes
fn rate(st: &AppState, key: &str, spec: (usize, f64), message: &str) -> ApiResult<()> {
    let wait = st.limiter.hit(key, spec.0, spec.1);
    if wait > 0 {
        return Err(ApiError::coded(429, "rate_limited", message)
            .with_header("retry-after", wait.to_string()));
    }
    Ok(())
}

/// `_json_body(request, key, cap)`: the list under `key` of a JSON object body.
async fn json_items(req: Request, key: &str, cap: usize) -> ApiResult<Vec<Value>> {
    let bytes = gb_core::extract::read_body(req).await?;
    let raw: &[u8] = bytes
        .strip_prefix(b"\xef\xbb\xbf".as_slice())
        .unwrap_or(&bytes);
    let body: Value = serde_json::from_slice(raw)
        .map_err(|_| ApiError::coded(400, "bad_request", "body must be JSON"))?;
    let items = match body {
        Value::Object(mut m) => m.remove(key),
        _ => None,
    };
    let Some(Value::Array(items)) = items else {
        return Err(ApiError::coded(
            400,
            "bad_request",
            format!("{key} must be a list"),
        ));
    };
    if items.len() > cap {
        return Err(ApiError::coded(
            400,
            "too_many",
            format!("at most {cap} {key} per request"),
        ));
    }
    Ok(items)
}

async fn post_diagnostics(
    State(st): State<AppState>,
    SyncUser(user): SyncUser,
    req: Request,
) -> ApiResult<Json<Value>> {
    let dev = if user.device_id.is_empty() {
        user.id.clone()
    } else {
        user.device_id.clone()
    };
    rate(
        &st,
        &format!("diag|{dev}"),
        DIAG_RATE,
        "too many problem reports from this phone, try again later",
    )?;
    let items = json_items(req, "reports", MAX_REPORTS).await?;
    let sec = known_secrets(&st).await;
    let n = now();
    // redaction is CPU work: off the async workers, and BEFORE the write lock
    let cleaned = tokio::task::spawn_blocking(move || {
        items
            .iter()
            .map(|it| clean::clean_report(it, &n, &sec))
            .collect::<Vec<_>>()
    })
    .await
    .map_err(ApiError::internal)?;
    let device = if user.device_id.is_empty() {
        format!("user:{}", user.id)
    } else {
        user.device_id.clone()
    };
    let res = st
        .db
        .write(move |tx| store::ingest_reports(tx, &device, &cleaned, &n))
        .await?;
    st.logbook.emit(
        "INFO",
        "system",
        &format!(
            "problem reports received: {} accepted, {} duplicates, {} rejected",
            res["accepted"], res["duplicates"], res["rejected"]
        ),
    );
    Ok(Json(res))
}

/// `has_consent`: the header on this call, else the account already shared product data.
async fn has_consent(st: &AppState, uid: &str, headers: &HeaderMap) -> ApiResult<bool> {
    if let Some(v) = headers.get(CONSENT_HEADER) {
        let s = String::from_utf8_lossy(v.as_bytes());
        if matches!(
            redact::py_strip(&s).to_lowercase().as_str(),
            "on" | "1" | "true" | "yes"
        ) {
            return Ok(true);
        }
    }
    let uid = uid.to_string();
    st.db
        .read(move |c| {
            let v: Option<Option<String>> = c
                .prepare_cached("SELECT last_contrib_at FROM users WHERE id=?")?
                .query_row(params![uid], |r| {
                    r.get::<_, Option<String>>("last_contrib_at")
                })
                .optional()?;
            Ok(matches!(v, Some(Some(s)) if !s.is_empty()))
        })
        .await
}

async fn post_label_corrections(
    State(st): State<AppState>,
    SyncUser(user): SyncUser,
    req: Request,
) -> ApiResult<Json<Value>> {
    rate(
        &st,
        &format!("labelcorr|{}", user.id),
        CORR_RATE,
        "too many label corrections, try again later",
    )?;
    if !has_consent(&st, &user.id, req.headers()).await? {
        return Err(ApiError::coded(
            403,
            "no_consent",
            "label corrections are accepted only when sharing product data with this server is switched on in the app",
        ));
    }
    let items = json_items(req, "records", MAX_CORRECTIONS).await?;
    let n = now();
    let cleaned: Vec<_> = items
        .iter()
        .map(|it| clean::clean_correction(it, &n))
        .collect();
    let uid = user.id.clone();
    let res = st
        .db
        .write(move |tx| store::ingest_corrections(tx, &uid, &cleaned, &n))
        .await?;
    st.logbook.emit(
        "INFO",
        "system",
        &format!(
            "label corrections received: {} accepted, {} duplicates, {} rejected",
            res["accepted"], res["duplicates"], res["rejected"]
        ),
    );
    Ok(Json(res))
}

// ------------------------------------------------------------------------------------------------ admin routes
async fn admin_reports(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    server_list(&st).await.map(Json)
}

#[derive(Deserialize)]
struct ExportQ {
    #[serde(default, deserialize_with = "lax_bool")]
    all: bool,
}

async fn admin_reports_export(
    State(st): State<AppState>,
    Q(q): Q<ExportQ>,
) -> ApiResult<Json<Value>> {
    let n = now();
    let text = st
        .db
        .read(move |c| store::export_text(c, q.all, &n))
        .await?;
    Ok(Json(json!({"text": text})))
}

async fn admin_reports_ack_all(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    server_ack_all(&st).await.map(Json)
}

async fn admin_report(
    State(st): State<AppState>,
    Path(rid): Path<String>,
) -> ApiResult<Json<Value>> {
    server_detail(&st, &rid).await.map(Json)
}

async fn admin_report_ack(
    State(st): State<AppState>,
    Path(rid): Path<String>,
) -> ApiResult<Json<Value>> {
    server_ack(&st, &rid).await.map(Json)
}

async fn admin_corrections(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    st.db.read(store::corrections_summary).await.map(Json)
}

async fn admin_corrections_accuracy(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    st.db.read(store::accuracy).await.map(Json)
}
