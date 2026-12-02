//! `<data>/version.json` and the min_build rule (SPEC 11). version.json is re-read only when its mtime/size
//! changes; the APK sha256 is computed once per APK mtime+size (never per request).
use crate::error::ApiError;
use crate::state::AppState;
use crate::util;
use http::HeaderMap;
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::io::Read;
use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

type FileKey = Option<(SystemTime, u64)>;

#[derive(Default)]
pub struct VersionCache {
    key: Option<(FileKey, FileKey)>,
    value: Option<Arc<Map<String, Value>>>,
    apk_key: FileKey,
    apk_val: Option<(String, u64)>,
}

fn file_key(p: &Path) -> FileKey {
    let m = std::fs::metadata(p).ok()?;
    if !m.is_file() {
        return None;
    }
    Some((m.modified().unwrap_or(SystemTime::UNIX_EPOCH), m.len()))
}

fn clean_history(h: Option<&Value>) -> Vec<Value> {
    let mut out: Vec<Map<String, Value>> = Vec::new();
    if let Some(Value::Array(items)) = h {
        for x in items {
            let Value::Object(m) = x else { continue };
            let ver_ok = matches!(m.get("version"), Some(Value::String(_)));
            let build_ok =
                matches!(m.get("build"), Some(Value::Number(n)) if n.is_i64() || n.is_u64());
            if !(ver_ok && build_ok) {
                continue;
            }
            let mut e = m.clone();
            for k in ["major", "minor"] {
                let ok =
                    matches!(m.get(k), Some(Value::Array(a)) if a.iter().all(|i| i.is_string()));
                if !ok {
                    e.insert(k.into(), json!([]));
                }
            }
            out.push(e);
        }
    }
    // newest first (stable sort like Python)
    out.sort_by_key(|e| -e.get("build").and_then(|b| b.as_i64()).unwrap_or(0));
    out.into_iter().take(20).map(Value::Object).collect()
}

fn sha256_file(p: &Path) -> Option<(String, u64)> {
    let mut f = std::fs::File::open(p).ok()?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 16];
    let mut n_total = 0u64;
    loop {
        let n = f.read(&mut buf).ok()?;
        if n == 0 {
            break;
        }
        n_total += n as u64;
        h.update(&buf[..n]);
    }
    Some((hex::encode(h.finalize()), n_total))
}

fn build_version(
    data: Option<Map<String, Value>>,
    apk: Option<(String, u64)>,
) -> Map<String, Value> {
    let mut v = Map::new();
    v.insert("version".into(), json!("0.1.0"));
    v.insert("build".into(), json!(1));
    v.insert("apk_url".into(), json!("/download/gymbuddy.apk"));
    v.insert("notes".into(), json!(""));
    if let Some(d) = &data {
        for k in ["version", "build", "apk_url", "notes", "sha256", "size"] {
            if let Some(x) = d.get(k) {
                let empty = x.is_null() || x.as_str() == Some("");
                if !empty {
                    v.insert(k.into(), x.clone());
                }
            }
        }
    }
    let mb = data
        .as_ref()
        .and_then(|d| d.get("min_build"))
        .and_then(|x| x.as_i64())
        .filter(|n| *n >= 0);
    v.insert("min_build".into(), json!(mb.unwrap_or(1)));
    v.insert(
        "history".into(),
        Value::Array(clean_history(data.as_ref().and_then(|d| d.get("history")))),
    );
    for k in ["major", "minor"] {
        let lst = data.as_ref().and_then(|d| d.get(k));
        let ok = matches!(lst, Some(Value::Array(a)) if a.iter().all(|i| i.is_string()));
        v.insert(
            k.into(),
            if ok {
                lst.cloned().unwrap_or(json!([]))
            } else {
                json!([])
            },
        );
    }
    if !v.contains_key("sha256") || !v.contains_key("size") {
        if let Some((sha, size)) = apk {
            v.entry("sha256").or_insert(json!(sha));
            v.entry("size").or_insert(json!(size));
        }
    }
    v
}

impl AppState {
    /// The update contract (`GET /api/version`). Cheap when nothing changed (two stat calls).
    pub fn read_version_blocking(&self) -> Arc<Map<String, Value>> {
        let vp = self.cfg.version_json();
        let ap = self.cfg.apk_path();
        let key = (file_key(&vp), file_key(&ap));
        {
            let c = self.version_cache.lock();
            if c.key.as_ref() == Some(&key) {
                if let Some(v) = &c.value {
                    return v.clone();
                }
            }
        }
        let data = if key.0.is_some() {
            util::read_json_object(&vp)
        } else {
            None
        };
        let needs_apk = !(data.as_ref().map(|d| {
            d.get("sha256")
                .map(|x| !x.is_null() && x.as_str() != Some(""))
                .unwrap_or(false)
                && d.get("size")
                    .map(|x| !x.is_null() && x.as_str() != Some(""))
                    .unwrap_or(false)
        }))
        .unwrap_or(false);
        let apk = if needs_apk && key.1.is_some() {
            let cached = {
                let c = self.version_cache.lock();
                if c.apk_key == key.1 {
                    c.apk_val.clone()
                } else {
                    None
                }
            };
            match cached {
                Some(v) => Some(v),
                None => {
                    let v = sha256_file(&ap);
                    let mut c = self.version_cache.lock();
                    c.apk_key = key.1;
                    c.apk_val = v.clone();
                    v
                }
            }
        } else {
            None
        };
        let v = Arc::new(build_version(data, apk));
        let mut c = self.version_cache.lock();
        c.key = Some(key);
        c.value = Some(v.clone());
        v
    }

    /// Async wrapper: the (rare) cache miss with an APK hash runs on the blocking pool.
    pub async fn read_version(&self) -> Arc<Map<String, Value>> {
        let st = self.clone();
        tokio::task::spawn_blocking(move || st.read_version_blocking())
            .await
            .unwrap_or_else(|_| Arc::new(build_version(None, None)))
    }

    pub async fn min_build(&self) -> i64 {
        self.read_version()
            .await
            .get("min_build")
            .and_then(|v| v.as_i64())
            .unwrap_or(1)
    }

    /// 426 gate: `Err(UpdateRequired)` when the client build is KNOWN and below min_build.
    pub async fn check_min_build(&self, headers: &HeaderMap) -> Result<(), ApiError> {
        let v = self.read_version().await;
        let mb = v.get("min_build").and_then(|x| x.as_i64()).unwrap_or(1);
        if let Some(b) = client_build(headers, &v) {
            if b < mb {
                return Err(ApiError::UpdateRequired(mb));
            }
        }
        Ok(())
    }
}

/// X-GymBuddy-Build (1-9 digits), else the build mapped from `User-Agent: GymBuddy/<version>` via history
/// (+ the current version), else None (unknown = allowed).
pub fn client_build(headers: &HeaderMap, v: &Map<String, Value>) -> Option<i64> {
    let h = headers
        .get("x-gymbuddy-build")
        .and_then(|x| x.to_str().ok())
        .unwrap_or("")
        .trim();
    if (1..=9).contains(&h.len()) && h.bytes().all(|b| b.is_ascii_digit()) {
        return h.parse().ok();
    }
    let ua = headers
        .get("user-agent")
        .and_then(|x| x.to_str().ok())
        .unwrap_or("");
    let rest = ua.strip_prefix("GymBuddy/")?;
    // (\d+(?:\.\d+)*)
    let mut end = 0;
    let b = rest.as_bytes();
    let mut i = 0;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    if i == 0 {
        return None;
    }
    end = end.max(i);
    loop {
        if end < b.len() && b[end] == b'.' && end + 1 < b.len() && b[end + 1].is_ascii_digit() {
            let mut j = end + 1;
            while j < b.len() && b[j].is_ascii_digit() {
                j += 1;
            }
            end = j;
        } else {
            break;
        }
    }
    let ver = &rest[..end];
    if let Some(Value::Array(hist)) = v.get("history") {
        // Python builds a dict: later entries override earlier ones with the same version
        let mut found: Option<i64> = None;
        for e in hist {
            if e.get("version").and_then(|x| x.as_str()) == Some(ver) {
                found = e.get("build").and_then(|x| x.as_i64());
            }
        }
        if found.is_some() {
            return found;
        }
    }
    let cur = match v.get("version") {
        Some(Value::String(s)) => s.clone(),
        Some(other) => other.to_string(),
        None => String::new(),
    };
    if cur == ver {
        return v.get("build").and_then(|x| x.as_i64());
    }
    None
}
