//! Streaming file answers with single-range support (SPEC 7: `bytes=a-b`, `a-`, `-n`; unsatisfiable -> 416;
//! malformed or multi-range -> ignored) plus optional ETag / Last-Modified / If-None-Match / If-Range (APK).
//! Files are streamed in 64 KiB chunks: a whole APK or video is never loaded into memory.
use axum::body::Body;
use axum::response::Response;
use http::{HeaderMap, HeaderName, HeaderValue, StatusCode};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio_util::io::ReaderStream;

pub const CHUNK: usize = 64 * 1024;

#[derive(Default, Clone)]
pub struct ServeOpts {
    /// Content-Type to send.
    pub mime: String,
    /// HEAD: same headers, no body.
    pub head: bool,
    /// Extra headers (nosniff, Cache-Control, CSP ...).
    pub extra: Vec<(&'static str, String)>,
    /// Add ETag + Last-Modified and honour If-None-Match / If-Modified-Since / If-Range.
    pub validators: bool,
    /// Send `Accept-Ranges: bytes` and honour Range.
    pub ranges: bool,
}

#[allow(clippy::result_unit_err)]
/// -> Ok(Some((start, end))) inclusive, Ok(None) = serve everything, Err(()) = unsatisfiable.
pub fn parse_range(header: &str, size: u64) -> Result<Option<(u64, u64)>, ()> {
    let h = header.trim();
    let Some(rest) = h.strip_prefix("bytes") else {
        return Ok(None);
    };
    let rest = rest.trim_start();
    let Some(rest) = rest.strip_prefix('=') else {
        return Ok(None);
    };
    let Some((a, b)) = rest.split_once('-') else {
        return Ok(None);
    };
    let (a, b) = (a.trim(), b.trim());
    if !(a.bytes().all(|c| c.is_ascii_digit()) && b.bytes().all(|c| c.is_ascii_digit())) {
        return Ok(None); // malformed or multi-range (a comma) -> whole file
    }
    if a.is_empty() && b.is_empty() {
        return Ok(None);
    }
    if !a.is_empty() {
        let a: u64 = a.parse().map_err(|_| ())?;
        let b: u64 = if b.is_empty() {
            size.saturating_sub(1)
        } else {
            b.parse().map_err(|_| ())?
        };
        let b = b.min(size.saturating_sub(1));
        if a >= size || a > b {
            return Err(());
        }
        return Ok(Some((a, b)));
    }
    let n: u64 = b.parse().map_err(|_| ())?;
    if n == 0 || size == 0 {
        return Err(());
    }
    Ok(Some((size.saturating_sub(n), size - 1)))
}

pub fn http_date(t: SystemTime) -> String {
    let dt: chrono::DateTime<chrono::Utc> = t.into();
    dt.format("%a, %d %b %Y %H:%M:%S GMT").to_string()
}

fn etag_of(mtime: SystemTime, size: u64) -> String {
    let ns = mtime
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("\"{:x}-{:x}\"", ns, size)
}

fn set(h: &mut HeaderMap, k: &str, v: &str) {
    if let (Ok(n), Ok(v)) = (
        HeaderName::from_bytes(k.as_bytes()),
        HeaderValue::from_str(v),
    ) {
        h.insert(n, v);
    }
}

/// Serve `path`. Returns None when the file does not exist (the caller picks the 404 body).
pub async fn serve_file(
    path: &Path,
    req: &HeaderMap,
    opts: ServeOpts,
) -> std::io::Result<Option<Response>> {
    let meta = match tokio::fs::metadata(path).await {
        Ok(m) if m.is_file() => m,
        _ => return Ok(None),
    };
    let size = meta.len();
    let mtime = meta.modified().unwrap_or(UNIX_EPOCH);
    let mut headers = HeaderMap::new();
    set(
        &mut headers,
        "content-type",
        if opts.mime.is_empty() {
            "application/octet-stream"
        } else {
            &opts.mime
        },
    );
    if opts.ranges {
        set(&mut headers, "accept-ranges", "bytes");
    }
    for (k, v) in &opts.extra {
        set(&mut headers, k, v);
    }
    let etag = etag_of(mtime, size);
    if opts.validators {
        set(&mut headers, "etag", &etag);
        set(&mut headers, "last-modified", &http_date(mtime));
        let inm = req
            .get("if-none-match")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("");
        if !inm.is_empty()
            && (inm.trim() == "*"
                || inm
                    .split(',')
                    .any(|t| t.trim().trim_start_matches("W/") == etag))
        {
            let mut r = Response::new(Body::empty());
            *r.status_mut() = StatusCode::NOT_MODIFIED;
            headers.remove("content-type");
            *r.headers_mut() = headers;
            return Ok(Some(r));
        }
    }
    let (mut start, mut end, mut status) = (0u64, size.saturating_sub(1), StatusCode::OK);
    let mut use_range = opts.ranges;
    if opts.validators {
        // If-Range: only honour the range when the validator still matches
        if let Some(ir) = req.get("if-range").and_then(|v| v.to_str().ok()) {
            let ir = ir.trim();
            if ir != etag && ir != http_date(mtime) {
                use_range = false;
            }
        }
    }
    if use_range {
        if let Some(rng) = req.get("range").and_then(|v| v.to_str().ok()) {
            match parse_range(rng, size) {
                Err(()) => {
                    let mut r = Response::new(Body::empty());
                    *r.status_mut() = StatusCode::RANGE_NOT_SATISFIABLE;
                    set(&mut headers, "content-range", &format!("bytes */{size}"));
                    *r.headers_mut() = headers;
                    return Ok(Some(r));
                }
                Ok(Some((a, b))) => {
                    start = a;
                    end = b;
                    status = StatusCode::PARTIAL_CONTENT;
                    set(
                        &mut headers,
                        "content-range",
                        &format!("bytes {a}-{b}/{size}"),
                    );
                }
                Ok(None) => {}
            }
        }
    }
    let length = if size == 0 { 0 } else { end - start + 1 };
    set(&mut headers, "content-length", &length.to_string());
    let body = if opts.head || length == 0 {
        Body::empty()
    } else {
        let mut f = tokio::fs::File::open(path).await?;
        if start > 0 {
            f.seek(std::io::SeekFrom::Start(start)).await?;
        }
        Body::from_stream(ReaderStream::with_capacity(f.take(length), CHUNK))
    };
    let mut r = Response::new(body);
    *r.status_mut() = status;
    *r.headers_mut() = headers;
    Ok(Some(r))
}

/// Media-type check used by media/vault serving: `^[a-z0-9][a-z0-9!#$&^_.+-]{0,60}/[a-z0-9][a-z0-9!#$&^_.+-]{0,60}$`.
pub fn valid_mime(m: &str) -> bool {
    fn part(p: &str) -> bool {
        let b = p.as_bytes();
        !b.is_empty()
            && b.len() <= 61
            && (b[0].is_ascii_lowercase() || b[0].is_ascii_digit())
            && b[1..]
                .iter()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || b"!#$&^_.+-".contains(c))
    }
    match m.split_once('/') {
        Some((a, b)) => part(a) && part(b),
        None => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ranges() {
        assert_eq!(parse_range("bytes=0-9", 100), Ok(Some((0, 9))));
        assert_eq!(parse_range("bytes=90-", 100), Ok(Some((90, 99))));
        assert_eq!(parse_range("bytes=-10", 100), Ok(Some((90, 99))));
        assert_eq!(parse_range("bytes=100-", 100), Err(()));
        assert_eq!(parse_range("bytes=0-1,3-4", 100), Ok(None));
        assert_eq!(parse_range("items=0-1", 100), Ok(None));
        assert_eq!(parse_range("bytes = 5 - 7", 100), Ok(Some((5, 7))));
    }
}
