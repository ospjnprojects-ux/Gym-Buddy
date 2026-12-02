//! Error answers (SPEC section 3). Every handler returns `ApiResult<T>`; the error variants produce exactly the
//! JSON shapes the Python server sends.
use axum::http::{HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use serde_json::{json, Map, Value};

pub type ApiResult<T> = Result<T, ApiError>;

/// Attached to a 500 response so the logbook middleware can file it in `logs/errors.json` (never sent to clients).
#[derive(Clone, Debug)]
pub struct InternalErrorInfo {
    pub kind: String,
    pub message: String,
}

#[derive(Debug)]
pub enum ApiError {
    /// `{"detail": "<text>"}` (FastAPI HTTPException).
    Detail {
        status: StatusCode,
        text: String,
        headers: Vec<(HeaderName, String)>,
    },
    /// `{"error","message"[, "detail"], ...extra}` (+ headers).
    Coded {
        status: StatusCode,
        code: String,
        message: String,
        with_detail: bool,
        extra: Map<String, Value>,
        headers: Vec<(HeaderName, String)>,
    },
    /// Any JSON body (product photo refusals, `{"error":"apk not found"}`, ...).
    Json {
        status: StatusCode,
        body: Value,
        headers: Vec<(HeaderName, String)>,
    },
    /// 426 update required.
    UpdateRequired(i64),
    /// 422 `{"detail":[{"loc","msg","type"}]}` (values never echoed).
    Validation(Vec<Value>),
    /// 500 `{"error":"server_error","message":"internal server error"}`; the text goes to the error store only.
    Internal { kind: String, message: String },
}

fn sc(status: u16) -> StatusCode {
    StatusCode::from_u16(status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR)
}

impl ApiError {
    /// `{"detail": text}`
    pub fn detail(status: u16, text: impl Into<String>) -> Self {
        ApiError::Detail {
            status: sc(status),
            text: text.into(),
            headers: vec![],
        }
    }
    /// `{"error","message","detail"}` (auth, registration, control, vault, reports, rate limits).
    pub fn coded(status: u16, code: impl Into<String>, message: impl Into<String>) -> Self {
        ApiError::Coded {
            status: sc(status),
            code: code.into(),
            message: message.into(),
            with_detail: true,
            extra: Map::new(),
            headers: vec![],
        }
    }
    /// `{"error","message"}` without `detail` (media, products, food reference).
    pub fn plain(status: u16, code: impl Into<String>, message: impl Into<String>) -> Self {
        ApiError::Coded {
            status: sc(status),
            code: code.into(),
            message: message.into(),
            with_detail: false,
            extra: Map::new(),
            headers: vec![],
        }
    }
    /// Any JSON body.
    pub fn json(status: u16, body: Value) -> Self {
        ApiError::Json {
            status: sc(status),
            body,
            headers: vec![],
        }
    }
    /// 401 `{"detail":"missing or invalid token"}` + WWW-Authenticate.
    pub fn unauthorized() -> Self {
        ApiError::detail(401, "missing or invalid token").with_header("www-authenticate", "Bearer")
    }
    /// 401 device_revoked (K1: the recommended detail text in both places).
    pub fn device_revoked() -> Self {
        ApiError::coded(
            401,
            "device_revoked",
            "this phone was signed out; log in again",
        )
        .with_header("www-authenticate", "Bearer")
    }
    /// Generic per-IP limiter answer: 429 `{"detail":"too many requests, try again later"}` + Retry-After.
    pub fn too_many(wait_s: u64) -> Self {
        ApiError::detail(429, "too many requests, try again later")
            .with_header("retry-after", wait_s.to_string())
    }
    pub fn not_found() -> Self {
        ApiError::detail(404, "Not Found")
    }
    pub fn internal(e: impl std::fmt::Display) -> Self {
        ApiError::Internal {
            kind: "Error".into(),
            message: e.to_string(),
        }
    }
    /// A single 422 entry.
    pub fn validation(loc: Vec<Value>, msg: &str, typ: &str) -> Self {
        ApiError::Validation(vec![json!({"loc": loc, "msg": msg, "type": typ})])
    }
    pub fn with_header(mut self, name: &'static str, value: impl Into<String>) -> Self {
        let n = HeaderName::from_static(name);
        match &mut self {
            ApiError::Detail { headers, .. }
            | ApiError::Coded { headers, .. }
            | ApiError::Json { headers, .. } => headers.push((n, value.into())),
            _ => {}
        }
        self
    }
    /// Extra keys for a coded error (e.g. `limit`, `quota`, `received`).
    pub fn with(mut self, key: &str, value: impl Into<Value>) -> Self {
        if let ApiError::Coded { extra, .. } = &mut self {
            extra.insert(key.to_string(), value.into());
        } else if let ApiError::Json {
            body: Value::Object(m),
            ..
        } = &mut self
        {
            m.insert(key.to_string(), value.into());
        }
        self
    }
    pub fn status(&self) -> StatusCode {
        match self {
            ApiError::Detail { status, .. }
            | ApiError::Coded { status, .. }
            | ApiError::Json { status, .. } => *status,
            ApiError::UpdateRequired(_) => StatusCode::UPGRADE_REQUIRED,
            ApiError::Validation(_) => StatusCode::UNPROCESSABLE_ENTITY,
            ApiError::Internal { .. } => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }
    /// The `error` code when there is one.
    pub fn code(&self) -> Option<&str> {
        match self {
            ApiError::Coded { code, .. } => Some(code),
            _ => None,
        }
    }
}

impl std::fmt::Display for ApiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} {:?}", self.status(), self.code())
    }
}

impl std::error::Error for ApiError {}

/// JSON response helper (compact, `application/json`).
pub fn json_response(status: StatusCode, body: &Value) -> Response {
    let bytes = serde_json::to_vec(body).unwrap_or_else(|_| b"{}".to_vec());
    let mut r = Response::new(axum::body::Body::from(bytes));
    *r.status_mut() = status;
    r.headers_mut().insert(
        http::header::CONTENT_TYPE,
        HeaderValue::from_static("application/json"),
    );
    r
}

fn add_headers(r: &mut Response, headers: Vec<(HeaderName, String)>) {
    for (k, v) in headers {
        if let Ok(v) = HeaderValue::from_str(&v) {
            r.headers_mut().insert(k, v);
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        match self {
            ApiError::Detail {
                status,
                text,
                headers,
            } => {
                let mut r = json_response(status, &json!({ "detail": text }));
                add_headers(&mut r, headers);
                r
            }
            ApiError::Coded {
                status,
                code,
                message,
                with_detail,
                extra,
                headers,
            } => {
                let mut m = Map::new();
                m.insert("error".into(), Value::String(code));
                m.insert("message".into(), Value::String(message.clone()));
                if with_detail {
                    m.insert("detail".into(), Value::String(message));
                }
                for (k, v) in extra {
                    m.insert(k, v);
                }
                let mut r = json_response(status, &Value::Object(m));
                add_headers(&mut r, headers);
                r
            }
            ApiError::Json {
                status,
                body,
                headers,
            } => {
                let mut r = json_response(status, &body);
                add_headers(&mut r, headers);
                r
            }
            ApiError::UpdateRequired(mb) => json_response(
                StatusCode::UPGRADE_REQUIRED,
                &json!({"error": "update_required", "min_build": mb, "message": "Please update Gym Buddy"}),
            ),
            ApiError::Validation(entries) => json_response(
                StatusCode::UNPROCESSABLE_ENTITY,
                &json!({ "detail": entries }),
            ),
            ApiError::Internal { kind, message } => {
                let mut r = json_response(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    &json!({"error": "server_error", "message": "internal server error"}),
                );
                r.extensions_mut()
                    .insert(InternalErrorInfo { kind, message });
                r
            }
        }
    }
}

impl From<rusqlite::Error> for ApiError {
    fn from(e: rusqlite::Error) -> Self {
        ApiError::Internal {
            kind: "sqlite3.Error".into(),
            message: e.to_string(),
        }
    }
}

impl From<std::io::Error> for ApiError {
    fn from(e: std::io::Error) -> Self {
        ApiError::Internal {
            kind: "OSError".into(),
            message: e.to_string(),
        }
    }
}

impl From<serde_json::Error> for ApiError {
    fn from(e: serde_json::Error) -> Self {
        ApiError::Internal {
            kind: "ValueError".into(),
            message: e.to_string(),
        }
    }
}

impl From<tokio::task::JoinError> for ApiError {
    fn from(e: tokio::task::JoinError) -> Self {
        ApiError::Internal {
            kind: "JoinError".into(),
            message: e.to_string(),
        }
    }
}
