//! Request extractors with FastAPI-compatible failures (SPEC 2.7): a JSON body that is not JSON, has wrong types or
//! misses fields -> `422 {"detail":[{"loc","msg","type"}]}`; submitted values are never echoed. Query strings with
//! wrong types -> 422 too. Booleans in typed bodies follow pydantic "lax" mode (`lax_bool`).
use crate::error::ApiError;
use axum::body::Bytes;
use axum::extract::{FromRequest, FromRequestParts, Request};
use http::request::Parts;
use serde::de::{self, DeserializeOwned, Deserializer};
use serde_json::{json, Value};

fn is_json_ct(ct: Option<&str>) -> bool {
    match ct {
        None => true,
        Some(ct) => {
            let main = ct
                .split(';')
                .next()
                .unwrap_or("")
                .trim()
                .to_ascii_lowercase();
            match main.split_once('/') {
                Some(("application", sub)) => sub == "json" || sub.ends_with("+json"),
                _ => false,
            }
        }
    }
}

/// Read the whole (already size-capped) body.
pub async fn read_body(req: Request) -> Result<Bytes, ApiError> {
    axum::body::to_bytes(req.into_body(), usize::MAX)
        .await
        .map_err(|_| ApiError::plain(413, "too_large", "request body too large"))
}

/// Parse body bytes like FastAPI: JSON when the content type is absent or JSON, else a 422.
/// `Ok(None)` for an empty body.
pub fn parse_json_body(ct: Option<&str>, bytes: &[u8]) -> Result<Option<Value>, ApiError> {
    if bytes.is_empty() {
        return Ok(None);
    }
    if !is_json_ct(ct) {
        return Err(ApiError::validation(
            vec![json!("body")],
            "Input should be a valid dictionary or object",
            "model_attributes_type",
        ));
    }
    match serde_json::from_slice::<Value>(bytes) {
        Ok(v) => Ok(Some(v)),
        Err(e) => Err(ApiError::validation(
            vec![json!("body"), json!(e.column())],
            "JSON decode error",
            "json_invalid",
        )),
    }
}

/// Deserialize a JSON value into `T`, mapping errors to a 422 with the failing path as `loc`.
pub fn from_value<T: DeserializeOwned>(v: Value) -> Result<T, ApiError> {
    serde_path_to_error::deserialize::<_, T>(v).map_err(|e| {
        let mut loc = vec![json!("body")];
        for seg in e.path().iter() {
            match seg {
                serde_path_to_error::Segment::Seq { index } => loc.push(json!(index)),
                serde_path_to_error::Segment::Map { key } => loc.push(json!(key)),
                serde_path_to_error::Segment::Enum { variant } => loc.push(json!(variant)),
                serde_path_to_error::Segment::Unknown => {}
            }
        }
        let inner = e.inner().to_string();
        let (msg, typ) = if inner.starts_with("missing field") {
            ("Field required", "missing")
        } else if inner.contains("invalid type") {
            ("Input should be a valid value", "type_error")
        } else {
            ("Value error", "value_error")
        };
        // the field name of a missing field is in the message: add it to loc (never the value)
        if typ == "missing" {
            if let Some(name) = inner.split('`').nth(1) {
                loc.push(json!(name));
            }
        }
        ApiError::Validation(vec![json!({"loc": loc, "msg": msg, "type": typ})])
    })
}

/// A required JSON body (`body: Model` in FastAPI).
pub struct JsonBody<T>(pub T);

#[axum::async_trait]
impl<S: Send + Sync, T: DeserializeOwned> FromRequest<S> for JsonBody<T> {
    type Rejection = ApiError;
    async fn from_request(req: Request, _state: &S) -> Result<Self, Self::Rejection> {
        let ct = req
            .headers()
            .get(http::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        let bytes = read_body(req).await?;
        match parse_json_body(ct.as_deref(), &bytes)? {
            None => Err(ApiError::validation(
                vec![json!("body")],
                "Field required",
                "missing",
            )),
            Some(v) => Ok(JsonBody(from_value(v)?)),
        }
    }
}

/// An optional JSON body (`body: Optional[Model] = None`): empty body or JSON `null` -> None.
pub struct OptJsonBody<T>(pub Option<T>);

#[axum::async_trait]
impl<S: Send + Sync, T: DeserializeOwned> FromRequest<S> for OptJsonBody<T> {
    type Rejection = ApiError;
    async fn from_request(req: Request, _state: &S) -> Result<Self, Self::Rejection> {
        let ct = req
            .headers()
            .get(http::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        let bytes = read_body(req).await?;
        match parse_json_body(ct.as_deref(), &bytes)? {
            None | Some(Value::Null) => Ok(OptJsonBody(None)),
            Some(v) => Ok(OptJsonBody(Some(from_value(v)?))),
        }
    }
}

/// Query string into `T`; failures -> 422 `loc: ["query", ...]`.
pub struct Q<T>(pub T);

#[axum::async_trait]
impl<S: Send + Sync, T: DeserializeOwned> FromRequestParts<S> for Q<T> {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, _state: &S) -> Result<Self, Self::Rejection> {
        let q = parts.uri.query().unwrap_or("");
        match serde_urlencoded_from_str::<T>(q) {
            Ok(v) => Ok(Q(v)),
            Err(_) => Err(ApiError::validation(
                vec![json!("query")],
                "Input should be a valid value",
                "type_error",
            )),
        }
    }
}

fn serde_urlencoded_from_str<T: DeserializeOwned>(q: &str) -> Result<T, ()> {
    // axum's Query extractor uses serde_urlencoded internally; reuse it through axum::extract::Query.
    let uri: http::Uri = format!("/?{q}").parse().map_err(|_| ())?;
    axum::extract::Query::<T>::try_from_uri(&uri)
        .map(|q| q.0)
        .map_err(|_| ())
}

/// Raw query parameters (last value wins), for handlers that validate by hand.
pub fn query_map(parts_uri: &http::Uri) -> std::collections::HashMap<String, String> {
    axum::extract::Query::<std::collections::HashMap<String, String>>::try_from_uri(parts_uri)
        .map(|q| q.0)
        .unwrap_or_default()
}

// ------------------------------------------------------------------------------------------- lax booleans
/// pydantic v2 lax bool: `true/false`, numbers `1/0`, strings `true yes on y t 1` / `false no off n f 0`
/// (case-insensitive). Anything else is an error (-> 422).
pub fn lax_bool_value(v: &Value) -> Option<bool> {
    match v {
        Value::Bool(b) => Some(*b),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                match i {
                    0 => Some(false),
                    1 => Some(true),
                    _ => None,
                }
            } else {
                match n.as_f64() {
                    Some(0.0) => Some(false),
                    Some(1.0) => Some(true),
                    _ => None,
                }
            }
        }
        // pydantic does NOT strip: " true " is a 422
        Value::String(s) => match s.to_ascii_lowercase().as_str() {
            "true" | "yes" | "on" | "y" | "t" | "1" => Some(true),
            "false" | "no" | "off" | "n" | "f" | "0" => Some(false),
            _ => None,
        },
        _ => None,
    }
}

/// `#[serde(deserialize_with = "lax_bool")]`
pub fn lax_bool<'de, D: Deserializer<'de>>(d: D) -> Result<bool, D::Error> {
    let v = Value::deserialize(d)?;
    lax_bool_value(&v)
        .ok_or_else(|| de::Error::custom("invalid type: Input should be a valid boolean"))
}

/// `#[serde(default, deserialize_with = "opt_lax_bool")]` for `Option<bool>` (null -> None).
pub fn opt_lax_bool<'de, D: Deserializer<'de>>(d: D) -> Result<Option<bool>, D::Error> {
    let v = Value::deserialize(d)?;
    if v.is_null() {
        return Ok(None);
    }
    lax_bool_value(&v)
        .map(Some)
        .ok_or_else(|| de::Error::custom("invalid type: Input should be a valid boolean"))
}

use serde::Deserialize;
