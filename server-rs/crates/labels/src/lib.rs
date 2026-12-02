//! gb-labels: label-read job queue (`labels_queue.json`), runner (one job at a time, RAM gate, phones-busy gate),
//! the worker subprocess protocol and the label.json outputs (SPEC 17). Port of labels.py + label_parse.py.
#![forbid(unsafe_code)]
// ApiError (core) is large; every handler returns it (same allowance as the other feature crates)
#![allow(clippy::result_large_err)]
use axum::http::HeaderMap;
use gb_core::prelude::*;
use std::path::PathBuf;
use std::sync::Arc;

pub mod parse;
pub mod service;

use service::Svc;

/// The one service per AppState (created on first use).
fn svc(st: &AppState) -> Arc<Svc> {
    static CREATE: parking_lot::Mutex<()> = parking_lot::Mutex::new(());
    if let Some(s) = st.ext_get::<Svc>() {
        return s;
    }
    let _g = CREATE.lock();
    if let Some(s) = st.ext_get::<Svc>() {
        return s;
    }
    let s = Arc::new(Svc::new(st));
    st.ext_set(s.clone());
    s
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> ApiResult<T> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(ApiError::internal)
}

/// Admin routes (full paths): /admin/labels, /admin/labels/read|cutout, /admin/labels/{barcode}[/image/{which}].
pub fn admin_router() -> Router<AppState> {
    Router::new()
        .route("/admin/labels", get(admin_status))
        // GET on read|cutout falls into /{barcode} like FastAPI (-> 400 bad barcode)
        .route("/admin/labels/read", post(admin_read).get(admin_one_read))
        .route(
            "/admin/labels/cutout",
            post(admin_cutout).get(admin_one_cutout),
        )
        .route("/admin/labels/:barcode", get(admin_one))
        .route("/admin/labels/:barcode/image/:which", get(admin_image))
}

async fn admin_status(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(status(&st, true).await?))
}

fn body_value(b: Option<Map<String, Value>>) -> Option<Value> {
    b.map(Value::Object)
}

async fn admin_read(
    State(st): State<AppState>,
    OptJsonBody(b): OptJsonBody<Map<String, Value>>,
) -> ApiResult<Json<Value>> {
    Ok(Json(trigger(&st, "read", body_value(b), "admin").await?))
}

async fn admin_cutout(
    State(st): State<AppState>,
    OptJsonBody(b): OptJsonBody<Map<String, Value>>,
) -> ApiResult<Json<Value>> {
    Ok(Json(trigger(&st, "cutout", body_value(b), "admin").await?))
}

async fn admin_one(
    State(st): State<AppState>,
    Path(barcode): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(result_or_error(&st, &barcode).await?))
}

async fn admin_one_read(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(result_or_error(&st, "read").await?))
}

async fn admin_one_cutout(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(result_or_error(&st, "cutout").await?))
}

/// Headers of every label / product image answer (SPEC 17).
pub fn image_headers() -> Vec<(&'static str, String)> {
    vec![
        ("x-content-type-options", "nosniff".into()),
        ("cache-control", "private, no-store".into()),
        (
            "content-security-policy",
            "default-src 'none'; sandbox".into(),
        ),
    ]
}

async fn admin_image(
    State(st): State<AppState>,
    Path((barcode, which)): Path<(String, String)>,
    headers: HeaderMap,
) -> ApiResult<Response> {
    let s = svc(&st);
    let p = blocking(move || s.image(&barcode, &which)).await?;
    let Some(p) = p else {
        return Err(ApiError::detail(404, "image not found"));
    };
    let opts = gb_core::files::ServeOpts {
        mime: "image/webp".into(),
        extra: image_headers(),
        ..Default::default()
    };
    match gb_core::files::serve_file(&p, &headers, opts).await? {
        Some(r) => Ok(r),
        None => Err(ApiError::detail(404, "image not found")),
    }
}

/// Start the background runner (call once at server start; resumes `running` jobs as `queued`).
pub fn start(st: &AppState) {
    svc(st).start(st);
}

/// Stop the runner: a running worker is killed by handle and its job re-queued.
pub async fn stop(st: &AppState) {
    if let Some(s) = st.ext_get::<Svc>() {
        s.stop().await;
    }
}

/// Product photo stored (phone or admin): queue a job when `labels.auto_queue` is on. Never fails.
pub fn on_photo_stored(st: &AppState, barcode: &str, role: &str) {
    let kind = if service::LABEL_ROLES.contains(&role) {
        "read"
    } else if role == "product" {
        "cutout"
    } else {
        return;
    };
    let (st, bc) = (st.clone(), barcode.to_string());
    let work = move || {
        if !service::config(&st).auto_queue {
            return;
        }
        if svc(&st)
            .enqueue(&st, kind, Some(&bc), false, "upload")
            .is_err()
        {
            st.logbook.emit("WARN", "system", "label auto-queue failed");
        }
    };
    match tokio::runtime::Handle::try_current() {
        Ok(h) => {
            h.spawn_blocking(work);
        }
        Err(_) => work(),
    }
}

/// `GET /admin/labels` body; `paths=false` for /control (no host paths: engine.python / engine.model_home omitted).
pub async fn status(st: &AppState, paths: bool) -> ApiResult<Value> {
    let (s, st2) = (svc(st), st.clone());
    blocking(move || s.status(&st2, paths)).await
}

/// `GET /admin/labels/{barcode}` body (400 bad barcode, 404 `no such product`).
pub async fn result_or_error(st: &AppState, barcode: &str) -> ApiResult<Value> {
    let (s, bc) = (svc(st), barcode.to_string());
    blocking(move || s.result(&bc)).await?
}

/// Path of a server-made image (`which` = cutout|clean) when it exists.
pub fn image(st: &AppState, barcode: &str, which: &str) -> Option<PathBuf> {
    svc(st).image(barcode, which)
}

/// `POST /admin/labels/read|cutout` logic: `kind` = "read"|"cutout", `body` the parsed JSON body (None = empty),
/// `source` = "admin"|"control"|"upload". -> `{queued[],already_queued[],skipped[]}` or the 400/404 errors.
pub async fn trigger(
    st: &AppState,
    kind: &str,
    body: Option<Value>,
    source: &str,
) -> ApiResult<Value> {
    let (bc, all) = match body {
        None | Some(Value::Null) => (None, false),
        Some(Value::Object(m)) => {
            let bc = match m.get("barcode") {
                None | Some(Value::Null) => None,
                Some(Value::String(s)) => Some(s.clone()),
                Some(_) => return Err(ApiError::detail(400, "barcode must be text")),
            };
            let all = match m.get("all") {
                None => false,
                Some(Value::Bool(b)) => *b,
                Some(_) => return Err(ApiError::detail(400, "all must be true or false")),
            };
            (bc, all)
        }
        Some(_) => return Err(ApiError::detail(400, "body must be a JSON object")),
    };
    let (s, st2, kind, source) = (svc(st), st.clone(), kind.to_string(), source.to_string());
    blocking(move || s.enqueue(&st2, &kind, bc.as_deref(), all, &source)).await?
}
