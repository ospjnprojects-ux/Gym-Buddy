//! Shared helpers of gb-files: data folders, id checks (no regex: hand-written, ASCII only), base64 like Python
//! `base64.b64decode(validate=True)` with url-safe tolerance, compact ASCII JSON, `.part` sweeping.
use base64::engine::{DecodePaddingMode, GeneralPurpose, GeneralPurposeConfig};
use base64::Engine;
use gb_core::prelude::*;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

/// Stale partial uploads older than this are removed (SPEC 8: 3 days).
pub const PARTIAL_MAX_AGE: Duration = Duration::from_secs(3 * 24 * 3600);

pub fn media_dir(st: &AppState) -> PathBuf {
    st.cfg.data.join("media")
}

pub fn vault_dir(st: &AppState) -> PathBuf {
    st.cfg.data.join("vault")
}

/// `<base>/<uid>`; the user id must be 32 lowercase hex BEFORE any path is built.
pub fn user_dir(base: &Path, uid: &str) -> ApiResult<PathBuf> {
    if !util::is_hex32(uid) {
        return Err(ApiError::internal("bad user id"));
    }
    Ok(base.join(uid))
}

/// Feedback media ids: `^[0-9a-fA-F][0-9a-fA-F-]{7,63}$`.
pub fn valid_media_id(s: &str) -> bool {
    let b = s.as_bytes();
    (8..=64).contains(&b.len())
        && b[0].is_ascii_hexdigit()
        && b[1..].iter().all(|c| c.is_ascii_hexdigit() || *c == b'-')
}

/// Vault item / media ids: `^[A-Za-z0-9_-]{8,128}$`.
pub fn valid_vault_id(s: &str) -> bool {
    let b = s.as_bytes();
    (8..=128).contains(&b.len())
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || *c == b'_' || *c == b'-')
}

const B64_IN: GeneralPurpose = GeneralPurpose::new(
    &base64::alphabet::STANDARD,
    GeneralPurposeConfig::new()
        .with_decode_allow_trailing_bits(true)
        .with_decode_padding_mode(DecodePaddingMode::RequireCanonical),
);

/// Python `vault.decode_blob`: url-safe characters mapped to standard, missing padding added, then a strict decode.
pub fn decode_blob(s: &str) -> Option<Vec<u8>> {
    if s.is_empty() {
        return None;
    }
    let mut t: String = s
        .chars()
        .map(|c| match c {
            '-' => '+',
            '_' => '/',
            x => x,
        })
        .collect();
    let m = t.len() % 4;
    if m != 0 {
        for _ in 0..(4 - m) {
            t.push('=');
        }
    }
    B64_IN.decode(t.as_bytes()).ok()
}

pub fn b64_out(b: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(b)
}

/// Python `_b64_bytes`: a base64 string of lo..=hi decoded bytes, else None.
pub fn b64_bytes(v: Option<&Value>, lo: usize, hi: usize) -> Option<Vec<u8>> {
    let s = v?.as_str()?;
    if s.is_empty() || s.len() > hi * 2 + 8 {
        return None;
    }
    let raw = decode_blob(s)?;
    if raw.len() < lo || raw.len() > hi {
        return None;
    }
    Some(raw)
}

/// `json.dumps(v, separators=(",", ":"))` (ensure_ascii).
pub fn dumps_compact(v: &Value) -> String {
    let mut out = String::new();
    write_compact(&mut out, v);
    out
}

fn write_str(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            ' '..='~' => out.push(c),
            _ => {
                let mut buf = [0u16; 2];
                for u in c.encode_utf16(&mut buf) {
                    out.push_str(&format!("\\u{:04x}", u));
                }
            }
        }
    }
    out.push('"');
}

fn write_compact(out: &mut String, v: &Value) {
    match v {
        Value::Null => out.push_str("null"),
        Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        Value::Number(n) => {
            if n.is_i64() || n.is_u64() {
                out.push_str(&n.to_string());
            } else {
                out.push_str(&pyjson::float_repr(n.as_f64().unwrap_or(0.0)));
            }
        }
        Value::String(s) => write_str(out, s),
        Value::Array(a) => {
            out.push('[');
            for (i, x) in a.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_compact(out, x);
            }
            out.push(']');
        }
        Value::Object(m) => {
            out.push('{');
            for (i, (k, x)) in m.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_str(out, k);
                out.push(':');
                write_compact(out, x);
            }
            out.push('}');
        }
    }
}

/// `.*.part` files directly in `dir` (temp uploads).
pub fn is_part_name(name: &str) -> bool {
    name.starts_with('.') && name.ends_with(".part") && name.len() > 6
}

/// Remove `.part` files in `dir` older than `PARTIAL_MAX_AGE` (blocking). Returns how many were removed.
pub fn sweep_dir(dir: &Path) -> usize {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return 0;
    };
    let now = SystemTime::now();
    let mut n = 0;
    for e in rd.flatten() {
        let name = e.file_name();
        let Some(name) = name.to_str() else { continue };
        if !is_part_name(name) {
            continue;
        }
        let Ok(m) = e.metadata() else { continue };
        if !m.is_file() {
            continue;
        }
        let old = m
            .modified()
            .ok()
            .and_then(|t| now.duration_since(t).ok())
            .map(|d| d > PARTIAL_MAX_AGE)
            .unwrap_or(false);
        if old && std::fs::remove_file(e.path()).is_ok() {
            n += 1;
        }
    }
    n
}

/// Sweep every per-user folder (32 hex names only) under `base` (blocking).
pub fn sweep_tree(base: &Path) -> usize {
    let Ok(rd) = std::fs::read_dir(base) else {
        return 0;
    };
    let mut n = 0;
    for e in rd.flatten() {
        let name = e.file_name();
        let Some(name) = name.to_str() else { continue };
        if util::is_hex32(name) && e.path().is_dir() {
            n += sweep_dir(&e.path());
        }
    }
    n
}

/// Body of a request parsed like Python `await request.json()` + `isinstance(b, dict)`: None for anything else.
pub fn json_object(bytes: &[u8]) -> Option<Map<String, Value>> {
    match serde_json::from_slice::<Value>(bytes).ok()? {
        Value::Object(m) => Some(m),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ids() {
        assert!(valid_media_id("0123abcd"));
        assert!(valid_media_id("A1b2c3d4-0000-1111-2222-333344445555"));
        assert!(!valid_media_id("-123abcd"));
        assert!(!valid_media_id("zz-not-hex"));
        assert!(!valid_media_id("0123abc"));
        assert!(valid_vault_id("item-0001"));
        assert!(!valid_vault_id("short"));
        assert!(!valid_vault_id("bad/id-123"));
    }
    #[test]
    fn b64() {
        assert_eq!(decode_blob("aGVsbG8"), Some(b"hello".to_vec()));
        assert_eq!(decode_blob("aGVsbG8="), Some(b"hello".to_vec()));
        assert_eq!(decode_blob("-_-_"), Some(vec![0xfb, 0xff, 0xbf]));
        assert_eq!(decode_blob("!!!"), None);
        assert_eq!(decode_blob(""), None);
        assert_eq!(decode_blob("abcde"), None);
        assert_eq!(decode_blob("ab==cd=="), None);
    }
    #[test]
    fn compact() {
        let v: Value =
            serde_json::from_str(r#"{"alg":"argon2id","m":65536,"x":[1.5,"é",null]}"#).unwrap();
        let want = format!(
            r#"{{"alg":"argon2id","m":65536,"x":[1.5,"{}u00e9",null]}}"#,
            '\\'
        );
        assert_eq!(dumps_compact(&v), want);
        assert_eq!(
            dumps_compact(&json!("a\u{7f}\u{1F600}")),
            format!("\"a{0}u007f{0}ud83d{0}ude00\"", '\\')
        );
    }
}
