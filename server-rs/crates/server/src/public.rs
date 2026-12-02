//! Public routes (SPEC 5): health, version, APK download, addresses, QR, landing page.
use axum::extract::{Query, State};
use axum::http::HeaderMap;
use axum::response::{Html, IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use gb_core::auth::rate_limit;
use gb_core::error::{ApiError, ApiResult};
use gb_core::files::{serve_file, ServeOpts};
use gb_core::net::ReqInfo;
use gb_core::state::AppState;
use gb_core::time::now_iso;
use serde::Deserialize;
use serde_json::{json, Value};

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/", get(landing))
        .route("/api/health", get(health))
        .route("/api/version", get(version))
        .route("/download/gymbuddy.apk", get(download_apk))
        .route("/api/addresses", get(addresses))
        .route("/qr.png", get(qr_png))
}

async fn health() -> Json<Value> {
    Json(json!({"ok": true, "server": "gymbuddy", "time": now_iso()}))
}

async fn version(State(st): State<AppState>) -> Json<Value> {
    Json(Value::Object((*st.read_version().await).clone()))
}

/// The published APK: streamed, with Range (resumable over a tunnel), ETag / Last-Modified / If-None-Match.
async fn download_apk(State(st): State<AppState>, headers: HeaderMap) -> ApiResult<Response> {
    let opts = ServeOpts {
        mime: "application/vnd.android.package-archive".into(),
        head: false,
        extra: vec![(
            "content-disposition",
            "attachment; filename=\"gymbuddy.apk\"".into(),
        )],
        validators: true,
        ranges: true,
    };
    match serve_file(&st.cfg.apk_path(), &headers, opts).await? {
        Some(r) => Ok(r),
        None => Err(ApiError::json(404, json!({"error": "apk not found"}))),
    }
}

async fn addresses(State(st): State<AppState>, info: ReqInfo) -> ApiResult<Json<Value>> {
    rate_limit(&st, &info, "public")?;
    Ok(Json(json!({"addresses": st.addresses(!info.proxied)})))
}

#[derive(Deserialize)]
struct QrQuery {
    via: Option<String>,
}

fn png_response(data: Vec<u8>) -> Response {
    let mut r = (axum::http::StatusCode::OK, data).into_response();
    r.headers_mut().insert(
        axum::http::header::CONTENT_TYPE,
        axum::http::HeaderValue::from_static("image/png"),
    );
    r.headers_mut().insert(
        axum::http::header::CACHE_CONTROL,
        axum::http::HeaderValue::from_static("no-store"),
    );
    r
}

async fn qr_png(
    State(st): State<AppState>,
    info: ReqInfo,
    Query(q): Query<QrQuery>,
) -> ApiResult<Response> {
    rate_limit(&st, &info, "qr")?;
    let via = q.via.unwrap_or_else(|| "lan".into());
    let pub_url = st.public_url();
    if via == "tunnel" && !info.proxied {
        let Some(tun) = st.tunnel_url() else {
            return Err(ApiError::plain(
                404,
                "not_available",
                "no tunnel is running",
            ));
        };
        return Ok(png_response(crate::qr::qr_png(&format!("{tun}/"))?));
    }
    let target = if via == "public" || info.proxied {
        match pub_url {
            Some(p) => format!("{p}/"),
            None => {
                return Err(ApiError::plain(
                    404,
                    "not_available",
                    "no public address is active",
                ))
            }
        }
    } else {
        let mut t = st.landing_url();
        if via == "tailscale" {
            if let Some(u) = st.tailscale_info().get("url").and_then(|x| x.as_str()) {
                t = format!("{u}/");
            }
        }
        t
    };
    Ok(png_response(crate::qr::qr_png(&target)?))
}

const PAGE: &str = include_str!("landing.html");
const LANDING_CSP: &str =
    "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

/// Python `html.escape(str(x))` (quote=True).
pub fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#x27;")
}

fn py_str(v: Option<&Value>) -> String {
    match v {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Null) | None => "None".into(),
        Some(Value::Bool(b)) => {
            if *b {
                "True".into()
            } else {
                "False".into()
            }
        }
        Some(other) => other.to_string(),
    }
}

async fn landing(State(st): State<AppState>, info: ReqInfo) -> ApiResult<Response> {
    rate_limit(&st, &info, "public")?;
    let v = st.read_version().await;
    let proxied = info.proxied;
    let t = st.tailscale_info();
    let pub_url = st.public_url();
    if pub_url.is_some() {
        st.note_public_seen();
    }
    let (mut lan, mut ts, mut pb, mut tn) =
        (String::new(), String::new(), String::new(), String::new());
    if !proxied {
        let ip = st.lan_ip();
        let port = st.cfg.port;
        lan = format!(
            "<div class=\"lbl\">At home (Wi-Fi)</div><div class=\"qr\"><img src=\"/qr.png?via=lan\" alt=\"QR code for {}\"></div>\
             <p class=\"hint\">Scan to open this page on your phone</p><div class=\"url\">{}</div>",
            esc(&format!("http://{ip}:{port}/")),
            esc(&format!("http://{ip}:{port}"))
        );
        ts = match t.get("url").and_then(|x| x.as_str()) {
            Some(u) => format!(
                "<div class=\"lbl\">Anywhere (Tailscale app needed)</div><div class=\"qr\"><img src=\"/qr.png?via=tailscale\" alt=\"QR code for {}\"></div><div class=\"url\">{}</div>",
                esc(u),
                esc(u)
            ),
            None => "<p class=\"hint\" style=\"margin-top:14px\">Anywhere access needs Tailscale running on this laptop.</p>".into(),
        };
        if let Some(tun) = st.tunnel_url() {
            tn = format!(
                "<div class=\"lbl\">Anywhere (tunnel)</div><div class=\"qr\"><img src=\"/qr.png?via=tunnel\" alt=\"QR code for {}\"></div><div class=\"url\">{}</div>",
                esc(&tun),
                esc(&tun)
            );
        }
    }
    if let Some(p) = &pub_url {
        pb = format!(
            "<div class=\"lbl\">Anywhere (no app needed)</div><div class=\"qr\"><img src=\"/qr.png?via=public\" alt=\"QR code for {}\"></div><div class=\"url\">{}</div>",
            esc(p),
            esc(p)
        );
    }
    let warn = if st.cfg.apk_path().is_file() || proxied {
        String::new()
    } else {
        "<div class=\"warn\">APK not published yet (run scripts/publish-apk.ps1)</div>".to_string()
    };
    let page = PAGE
        .replace("__LAN__", &lan)
        .replace("__TS__", &ts)
        .replace("__PUB__", &pb)
        .replace("__TUN__", &tn)
        .replace("__VERSION__", &esc(&py_str(v.get("version"))))
        .replace("__BUILD__", &esc(&py_str(v.get("build"))))
        .replace("__APK__", &esc(&py_str(v.get("apk_url"))))
        .replace("__NOTES__", &esc(&py_str(v.get("notes"))))
        .replace("__WARN__", &warn);
    let mut r = Html(page).into_response();
    let h = r.headers_mut();
    h.insert(
        "content-security-policy",
        axum::http::HeaderValue::from_static(LANDING_CSP),
    );
    h.insert(
        axum::http::header::CACHE_CONTROL,
        axum::http::HeaderValue::from_static("no-store"),
    );
    h.insert(
        "permissions-policy",
        axum::http::HeaderValue::from_static("camera=(), microphone=(), geolocation=()"),
    );
    Ok(r)
}
