//! Small shared helpers: random tokens (Python `secrets`), hashes, constant-time compare, atomic file writes,
//! id validation.
use base64::Engine;
use rand::rngs::OsRng;
use rand::{Rng, RngCore};
use sha2::{Digest, Sha256};
use std::io::Write;
use std::path::{Path, PathBuf};

/// Python `secrets.token_urlsafe(n)`: n random bytes, url-safe base64 without padding.
pub fn token_urlsafe(n: usize) -> String {
    let mut b = vec![0u8; n];
    OsRng.fill_bytes(&mut b);
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(&b)
}

/// Python `secrets.token_hex(n)`: 2n lowercase hex chars.
pub fn token_hex(n: usize) -> String {
    let mut b = vec![0u8; n];
    OsRng.fill_bytes(&mut b);
    hex::encode(b)
}

pub fn random_bytes(n: usize) -> Vec<u8> {
    let mut b = vec![0u8; n];
    OsRng.fill_bytes(&mut b);
    b
}

/// `n` characters drawn uniformly from `alphabet` (Python `secrets.choice`).
pub fn random_code(alphabet: &str, n: usize) -> String {
    let chars: Vec<char> = alphabet.chars().collect();
    (0..n)
        .map(|_| chars[OsRng.gen_range(0..chars.len())])
        .collect()
}

pub fn sha256_hex(data: impl AsRef<[u8]>) -> String {
    hex::encode(Sha256::digest(data.as_ref()))
}

pub fn sha1_hex(data: impl AsRef<[u8]>) -> String {
    use sha1::Sha1;
    hex::encode(Sha1::digest(data.as_ref()))
}

/// Constant-time equality of two byte strings (length leaks only).
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    use subtle::ConstantTimeEq;
    a.len() == b.len() && bool::from(a.ct_eq(b))
}

/// `^[0-9a-f]{32}$` (user ids; the only allowed per-user directory names).
pub fn is_hex32(s: &str) -> bool {
    s.len() == 32 && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

pub fn is_hex(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_hexdigit())
}

/// `^[0-9]{8,14}$`
pub fn is_barcode(s: &str) -> bool {
    (8..=14).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_digit())
}

/// Write a file atomically: `<dir>/.<name>.<hex>.part` then rename over the target.
pub fn write_atomic(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let dir = path.parent().unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(dir)?;
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("file");
    let tmp: PathBuf = dir.join(format!(".{}.{}.part", name, token_hex(4)));
    {
        let mut f = std::fs::File::create(&tmp)?;
        f.write_all(data)?;
        f.sync_all().ok();
    }
    match std::fs::rename(&tmp, path) {
        Ok(()) => Ok(()),
        Err(e) => {
            let _ = std::fs::remove_file(&tmp);
            Err(e)
        }
    }
}

/// Write a file atomically through `<path>.tmp` (settings.json style).
pub fn write_via_tmp(path: &Path, data: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut tmp = path.as_os_str().to_owned();
    tmp.push(".tmp");
    let tmp = PathBuf::from(tmp);
    std::fs::write(&tmp, data)?;
    std::fs::rename(&tmp, path)
}

/// Read a UTF-8 text file, dropping a BOM (`utf-8-sig`).
pub fn read_text_sig(path: &Path) -> std::io::Result<String> {
    let b = std::fs::read(path)?;
    let b = b.strip_prefix(&[0xEF, 0xBB, 0xBF][..]).unwrap_or(&b);
    Ok(String::from_utf8_lossy(b).into_owned())
}

/// Read a JSON object file (utf-8-sig); None when missing/invalid/not an object.
pub fn read_json_object(path: &Path) -> Option<serde_json::Map<String, serde_json::Value>> {
    let t = read_text_sig(path).ok()?;
    match serde_json::from_str::<serde_json::Value>(&t).ok()? {
        serde_json::Value::Object(m) => Some(m),
        _ => None,
    }
}

/// Truncate to at most `n` characters (Python `s[:n]`).
pub fn cut(s: &str, n: usize) -> String {
    s.chars().take(n).collect()
}

/// Python `str.strip()` (unicode whitespace).
pub fn py_strip(s: &str) -> &str {
    s.trim()
}

/// Size of all files below `dir` (recursive), 0 when missing.
pub fn dir_size(dir: &Path) -> u64 {
    let mut total = 0;
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&d) else {
            continue;
        };
        for e in rd.flatten() {
            if let Ok(m) = e.metadata() {
                if m.is_dir() {
                    stack.push(e.path());
                } else {
                    total += m.len();
                }
            }
        }
    }
    total
}
