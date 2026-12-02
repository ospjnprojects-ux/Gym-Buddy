//! Who is calling (SPEC section 1): loopback / proxied / client IP / client kind. Computed once per request by the
//! server middleware and stored in the request extensions as `ReqInfo`; handlers take it as an extractor.
use crate::error::ApiError;
use axum::extract::FromRequestParts;
use http::request::Parts;
use http::HeaderMap;
use std::net::IpAddr;

/// Proxy headers: any one makes a request "proxied" (plus every `Tailscale-*` header).
pub const FORWARD_HEADERS: [&str; 9] = [
    "x-forwarded-for",
    "x-forwarded-host",
    "x-forwarded-proto",
    "x-forwarded-port",
    "forwarded",
    "x-real-ip",
    "cf-connecting-ip",
    "true-client-ip",
    "via",
];

#[derive(Clone, Debug)]
pub struct ReqInfo {
    /// Socket peer as text (`127.0.0.1`, `::1`, ...). IPv4-mapped IPv6 is shown as IPv4.
    pub peer: String,
    /// The peer is exactly 127.0.0.1 or ::1.
    pub loopback: bool,
    /// Any proxy header present.
    pub proxied: bool,
    /// Address for limits / tracking (peer, or the rightmost X-Forwarded-For entry for a proxied loopback request).
    pub client_ip: String,
    /// "local" | "lan" | "tunnel" (headers decide, SPEC 13).
    pub kind: &'static str,
}

impl ReqInfo {
    /// A genuine local process: loopback peer and no proxy header. Exempt from per-IP limits.
    pub fn local_direct(&self) -> bool {
        self.loopback && !self.proxied
    }
}

pub fn normalize_peer(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => IpAddr::V4(v4),
            None => IpAddr::V6(v6),
        },
        v4 => v4,
    }
}

pub fn is_loopback_str(s: &str) -> bool {
    s == "127.0.0.1" || s == "::1"
}

pub fn headers_proxied(h: &HeaderMap) -> bool {
    h.keys().any(|k| {
        let n = k.as_str();
        FORWARD_HEADERS.contains(&n) || n.starts_with("tailscale-")
    })
}

/// The rightmost X-Forwarded-For entry when it is a valid address, else "proxied-unknown".
pub fn xff_client(h: &HeaderMap) -> String {
    let joined: Vec<String> = h
        .get_all("x-forwarded-for")
        .iter()
        .filter_map(|v| v.to_str().ok().map(|s| s.to_string()))
        .collect();
    let joined = joined.join(",");
    let parts: Vec<&str> = joined
        .split(',')
        .map(|x| x.trim())
        .filter(|x| !x.is_empty())
        .collect();
    if let Some(last) = parts.last() {
        let t = last.trim_matches(|c| c == '[' || c == ']');
        if let Ok(ip) = t.parse::<IpAddr>() {
            return ip.to_string();
        }
    }
    "proxied-unknown".to_string()
}

pub fn build(peer: IpAddr, headers: &HeaderMap) -> ReqInfo {
    let peer = normalize_peer(peer).to_string();
    let loopback = is_loopback_str(&peer);
    let proxied = headers_proxied(headers);
    let client_ip = if loopback && proxied {
        xff_client(headers)
    } else {
        peer.clone()
    };
    let kind = if proxied {
        "tunnel"
    } else if loopback {
        "local"
    } else {
        "lan"
    };
    ReqInfo {
        peer,
        loopback,
        proxied,
        client_ip,
        kind,
    }
}

#[axum::async_trait]
impl<S: Send + Sync> FromRequestParts<S> for ReqInfo {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, _state: &S) -> Result<Self, Self::Rejection> {
        parts
            .extensions
            .get::<ReqInfo>()
            .cloned()
            .ok_or_else(|| ApiError::internal("request info missing"))
    }
}

/// A header as trimmed text ("" when absent or not text).
pub fn header_str<'a>(h: &'a HeaderMap, name: &str) -> &'a str {
    h.get(name)
        .and_then(|v| v.to_str().ok())
        .map(|s| s.trim())
        .unwrap_or("")
}
