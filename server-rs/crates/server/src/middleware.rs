//! The cross-cutting request pipeline of SPEC section 2, in order: logbook (outermost) -> client tracking ->
//! /admin lockout -> header sanity -> body caps -> early 401 for unauthenticated /api writes -> the route ->
//! security headers, 404/405 bodies, 500 for panics, 413 when a streamed body went over its cap.
use axum::body::Body;
use axum::extract::{ConnectInfo, MatchedPath, Request};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use bytes::Bytes;
use futures_util::FutureExt;
use gb_core::auth::{self, TokenState, UserSlot};
use gb_core::error::{json_response, ApiError, InternalErrorInfo};
use gb_core::logbook::{self, RequestDone};
use gb_core::net::{self, ReqInfo};
use gb_core::state::AppState;
use gb_core::tracking::Seen;
use gb_core::util::ct_eq;
use http::{HeaderValue, StatusCode};
use http_body::Frame;
use serde_json::json;
use std::net::SocketAddr;
use std::panic::AssertUnwindSafe;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Instant;

pub const MAX_HEADERS: usize = 100;
pub const MAX_HEADER_VALUE: usize = 8192;
pub const MAX_HEADER_NAME: usize = 256;
const MIB: u64 = 1024 * 1024;

/// Largest request body accepted per route family (SPEC 2.3).
pub fn body_cap(path: &str) -> u64 {
    if path.starts_with("/api/media/") {
        81 * MIB
    } else if path.contains("/photo/")
        && (path.starts_with("/api/products/") || path.starts_with("/admin/products/"))
    {
        9 * MIB
    } else if path == "/api/vault/items" {
        24 * MIB
    } else if path.starts_with("/api/vault/media/") {
        65 * MIB
    } else if path == "/api/sync" {
        8 * MIB
    } else if path == "/api/diagnostics" || path == "/api/label-corrections" {
        671_744
    } else if path.starts_with("/admin/") {
        9 * MIB
    } else if path.starts_with("/control") {
        64 * 1024
    } else {
        2 * MIB
    }
}

/// Template of the matched route, copied from the request into the response by `route_marker`.
#[derive(Clone)]
pub struct MatchedRoute(pub String);

/// Inner layer (runs after routing): remembers the matched route template for the logbook.
pub async fn route_marker(req: Request, next: Next) -> Response {
    let tpl = req
        .extensions()
        .get::<MatchedPath>()
        .map(|m| logbook::template_of(m.as_str()));
    let mut resp = next.run(req).await;
    if let Some(t) = tpl {
        resp.extensions_mut().insert(MatchedRoute(t));
    }
    resp
}

/// A body wrapper that counts bytes and fails once the cap is passed (also for chunked bodies).
struct CappedBody {
    inner: Body,
    seen: u64,
    cap: u64,
    over: Arc<AtomicBool>,
    counter: Arc<AtomicU64>,
    /// The unread rest of an over-cap body, kept so the middleware can drain it (no TCP reset on Windows).
    rest: Arc<parking_lot::Mutex<Option<Body>>>,
    ended: bool,
}

impl Drop for CappedBody {
    fn drop(&mut self) {
        // the handler stopped reading early (e.g. a per-kind 413): keep the rest so the middleware drains it
        if !self.ended && !http_body::Body::is_end_stream(&self.inner) {
            let mut g = self.rest.lock();
            if g.is_none() {
                *g = Some(std::mem::replace(&mut self.inner, Body::empty()));
            }
        }
    }
}

impl http_body::Body for CappedBody {
    type Data = Bytes;
    type Error = axum::Error;

    fn poll_frame(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Bytes>, Self::Error>>> {
        let this = self.get_mut();
        match Pin::new(&mut this.inner).poll_frame(cx) {
            Poll::Ready(Some(Ok(f))) => {
                if let Some(d) = f.data_ref() {
                    this.seen += d.len() as u64;
                    this.counter.fetch_add(d.len() as u64, Ordering::Relaxed);
                    if this.seen > this.cap {
                        this.over.store(true, Ordering::Relaxed);
                        *this.rest.lock() = Some(std::mem::replace(&mut this.inner, Body::empty()));
                        return Poll::Ready(Some(Err(axum::Error::new("request body too large"))));
                    }
                }
                Poll::Ready(Some(Ok(f)))
            }
            Poll::Ready(None) => {
                this.ended = true;
                Poll::Ready(None)
            }
            other => other,
        }
    }

    fn is_end_stream(&self) -> bool {
        self.inner.is_end_stream()
    }

    fn size_hint(&self) -> http_body::SizeHint {
        self.inner.size_hint()
    }
}

/// Early answers carry nosniff + no-referrer only (SPEC 2.5).
fn early(status: u16, body: serde_json::Value) -> Response {
    let mut r = json_response(
        StatusCode::from_u16(status).unwrap_or(StatusCode::BAD_REQUEST),
        &body,
    );
    add_basic_headers(&mut r);
    r
}

fn add_basic_headers(r: &mut Response) {
    let h = r.headers_mut();
    h.entry("x-content-type-options")
        .or_insert(HeaderValue::from_static("nosniff"));
    h.entry("referrer-policy")
        .or_insert(HeaderValue::from_static("no-referrer"));
}

fn too_large(cap: u64) -> Response {
    early(
        413,
        json!({"error": "too_large", "message": "request body too large", "limit": cap}),
    )
}

fn admin_denied(st: &AppState, info: &ReqInfo, headers: &http::HeaderMap) -> bool {
    if !info.loopback || info.proxied {
        return true;
    }
    let real = st.admin_token();
    let Some(tok) = headers.get("x-admin-token") else {
        return true;
    };
    if real.is_empty() {
        return true;
    }
    !ct_eq(tok.as_bytes(), real.as_bytes())
}

/// The outermost middleware (one function so the order of SPEC 2 is explicit).
pub async fn pipeline(
    axum::extract::State(st): axum::extract::State<AppState>,
    req: Request,
    next: Next,
) -> Response {
    let t0 = Instant::now();
    let method = req.method().as_str().to_string();
    let path = req.uri().path().to_string();
    let peer = req
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|c| c.0.ip())
        .unwrap_or(std::net::IpAddr::V4(std::net::Ipv4Addr::UNSPECIFIED));
    let info = net::build(peer, req.headers());
    let lower = path.to_ascii_lowercase();
    let is_admin_path = lower.trim_start_matches('/').starts_with("admin");
    let is_admin_or_control = is_admin_path || lower.trim_start_matches('/').starts_with("control");
    let bytes_in = Arc::new(AtomicU64::new(0));
    let lb_id = if is_admin_or_control {
        None
    } else {
        Some(
            st.logbook
                .begin(&method, &path_route_hint(&st, &path), info.kind),
        )
    };

    let (resp, route_tpl) = handle(
        &st,
        req,
        next,
        &info,
        &path,
        &method,
        is_admin_path,
        bytes_in.clone(),
    )
    .await;
    let mut resp = resp;

    // ---- bookkeeping (never breaks the request)
    let status = resp.status().as_u16();
    let route = st.logbook.route_of(route_tpl.as_deref(), &path);
    if let Some(e) = resp.extensions().get::<InternalErrorInfo>().cloned() {
        st.logbook
            .capture_error(&e.kind, &e.message, &route, 500, logbook::cat_of(&path));
    }
    let bytes_out = if method == "HEAD" {
        0
    } else {
        resp.headers()
            .get(http::header::CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.parse().ok())
            .unwrap_or(0)
    };
    st.logbook.finish(
        lb_id,
        RequestDone {
            method: &method,
            path: &path,
            route: &route,
            status,
            ms: t0.elapsed().as_millis() as u64,
            client_kind: info.kind,
            bytes_in: bytes_in.load(Ordering::Relaxed),
            bytes_out,
        },
    );
    add_basic_headers(&mut resp);
    resp
}

fn path_route_hint(st: &AppState, path: &str) -> String {
    st.logbook.route_of(None, path)
}

#[allow(clippy::too_many_arguments)]
async fn handle(
    st: &AppState,
    mut req: Request,
    next: Next,
    info: &ReqInfo,
    path: &str,
    method: &str,
    is_admin_path: bool,
    bytes_in: Arc<AtomicU64>,
) -> (Response, Option<String>) {
    // ---- client tracking (SPEC 15): every request except /admin and /control
    let track = !(path.starts_with("/admin") || path.starts_with("/control"));
    let slot = UserSlot::default();
    req.extensions_mut().insert(slot.clone());
    req.extensions_mut().insert(info.clone());

    // 1. /admin lockout: one answer for every failure, any path, any method
    if is_admin_path && admin_denied(st, info, req.headers()) {
        do_track(st, track, path, info, req.headers().clone(), &slot).await;
        return (early(403, json!({"detail": "forbidden"})), None);
    }
    // 2. header sanity
    let h = req.headers();
    if h.len() > MAX_HEADERS
        || h.iter()
            .any(|(k, v)| v.len() > MAX_HEADER_VALUE || k.as_str().len() > MAX_HEADER_NAME)
    {
        return (
            early(
                431,
                json!({"error": "headers_too_large", "message": "request headers too large"}),
            ),
            None,
        );
    }
    let mut declared: Option<u64> = None;
    for v in h.get_all(http::header::CONTENT_LENGTH) {
        match v
            .to_str()
            .ok()
            .map(|s| s.trim())
            .and_then(|s| s.parse::<u64>().ok())
        {
            Some(n) => declared = Some(n),
            None => {
                return (
                    early(
                        400,
                        json!({"error": "bad_request", "message": "bad Content-Length"}),
                    ),
                    None,
                )
            }
        }
    }
    // 3. body caps
    let cap = body_cap(path);
    if let Some(n) = declared.filter(|n| *n > cap) {
        let (_, body) = req.into_parts();
        drain(body, n).await;
        return (too_large(cap), None);
    }
    // 4. early 401 for unauthenticated writes (before routing, before the body is read)
    let is_write = matches!(method, "POST" | "PUT" | "PATCH" | "DELETE");
    if is_write && path.starts_with("/api/") && !path.starts_with("/api/auth/") {
        match auth::token_state(st, req.headers()).await {
            TokenState::Ok => {}
            TokenState::Revoked => {
                do_track(st, track, path, info, req.headers().clone(), &slot).await;
                let mut r = ApiError::device_revoked().into_response();
                add_basic_headers(&mut r);
                return (r, None);
            }
            TokenState::Invalid => {
                do_track(st, track, path, info, req.headers().clone(), &slot).await;
                let mut r = ApiError::unauthorized().into_response();
                add_basic_headers(&mut r);
                return (r, None);
            }
        }
    }
    let over = Arc::new(AtomicBool::new(false));
    let (parts, body) = req.into_parts();
    let rest: Arc<parking_lot::Mutex<Option<Body>>> = Arc::new(parking_lot::Mutex::new(None));
    let capped = CappedBody {
        inner: body,
        seen: 0,
        cap,
        over: over.clone(),
        counter: bytes_in,
        rest: rest.clone(),
        ended: false,
    };
    let req = Request::from_parts(parts, Body::new(capped));
    let track_headers = req.headers().clone();

    // ---- the route itself; a panic becomes a 500 (SPEC 2.6)
    let fut = AssertUnwindSafe(next.run(req)).catch_unwind();
    let mut resp = match fut.await {
        Ok(r) => r,
        Err(p) => {
            let msg = p
                .downcast_ref::<&str>()
                .map(|s| s.to_string())
                .or_else(|| p.downcast_ref::<String>().cloned())
                .unwrap_or_else(|| "panic".into());
            ApiError::Internal {
                kind: "panic".into(),
                message: msg,
            }
            .into_response()
        }
    };
    if track {
        track_after(st, path, info, &track_headers, &slot).await;
    }
    if over.load(Ordering::Relaxed) {
        let left = rest.lock().take();
        if let Some(b) = left {
            drain(b, DRAIN_MAX).await;
        }
        return (too_large(cap), None);
    }
    // a handler that answered without reading the whole body: drain it (bounded) so the answer is not lost
    let left = rest.lock().take();
    if let Some(b) = left {
        drain(b, declared.unwrap_or(DRAIN_MAX)).await;
    }
    let route = resp.extensions().get::<MatchedRoute>().map(|m| m.0.clone());
    // ---- HEAD exists only where declared (the media routes); axum answers HEAD for every GET route
    if method == "HEAD"
        && !(path.starts_with("/api/media/")
            || path.starts_with("/api/vault/media/")
            || path.starts_with("/admin/media/"))
        && !(resp.status() == StatusCode::NOT_FOUND && route.is_none())
    {
        resp = json_response(
            StatusCode::METHOD_NOT_ALLOWED,
            &json!({"detail": "Method Not Allowed"}),
        );
    }
    // ---- 405 / 404 bodies like FastAPI
    if resp.status() == StatusCode::METHOD_NOT_ALLOWED
        && resp.headers().get(http::header::CONTENT_TYPE).is_none()
    {
        let allow = resp.headers().get(http::header::ALLOW).cloned();
        resp = json_response(
            StatusCode::METHOD_NOT_ALLOWED,
            &json!({"detail": "Method Not Allowed"}),
        );
        if let Some(a) = allow {
            resp.headers_mut().insert(http::header::ALLOW, a);
        }
    }
    // ---- security headers
    let hm = resp.headers_mut();
    hm.entry("x-content-type-options")
        .or_insert(HeaderValue::from_static("nosniff"));
    hm.entry("referrer-policy")
        .or_insert(HeaderValue::from_static("no-referrer"));
    hm.entry("x-frame-options")
        .or_insert(HeaderValue::from_static("DENY"));
    if path.starts_with("/control") {
        hm.entry(http::header::CACHE_CONTROL)
            .or_insert(HeaderValue::from_static("no-store"));
    }
    (resp, route)
}

async fn do_track(
    st: &AppState,
    track: bool,
    path: &str,
    info: &ReqInfo,
    headers: http::HeaderMap,
    slot: &UserSlot,
) {
    if track {
        track_after(st, path, info, &headers, slot).await;
    }
}

async fn track_after(
    st: &AppState,
    path: &str,
    info: &ReqInfo,
    headers: &http::HeaderMap,
    slot: &UserSlot,
) {
    let ua = net::header_str(headers, "user-agent");
    let dev = net::header_str(headers, "x-gymbuddy-device");
    if net::is_loopback_str(&info.client_ip)
        && path == "/api/health"
        && dev.is_empty()
        && !ua.starts_with("GymBuddy/")
    {
        return; // local health probes (CLI/GUI) are not devices
    }
    let mut username = slot.0.lock().clone();
    if username.is_none() && headers.contains_key(http::header::AUTHORIZATION) {
        username = auth::bearer_username(st, headers).await;
    }
    st.clients.track(Seen {
        path,
        ip: &info.client_ip,
        user_agent: headers
            .get("user-agent")
            .and_then(|v| v.to_str().ok())
            .unwrap_or(""),
        device: dev,
        build_header: net::header_str(headers, "x-gymbuddy-build"),
        username,
    });
}

/// `404 {"detail":"Not Found"}` for unknown paths.
pub async fn not_found() -> Response {
    ApiError::not_found().into_response()
}

/// Read and discard (bounded) what the client is still sending, so the 413 reaches it instead of a TCP reset.
const DRAIN_MAX: u64 = 96 * 1024 * 1024;
async fn drain(body: Body, declared: u64) {
    use http_body_util::BodyExt;
    let limit = declared.min(DRAIN_MAX);
    let fut = async move {
        let mut body = body;
        let mut seen = 0u64;
        while let Some(Ok(f)) = body.frame().await {
            if let Some(d) = f.data_ref() {
                seen += d.len() as u64;
                if seen >= limit {
                    break;
                }
            }
        }
    };
    let _ = tokio::time::timeout(std::time::Duration::from_secs(30), fut).await;
}
