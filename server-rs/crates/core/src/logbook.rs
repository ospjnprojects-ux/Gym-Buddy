//! Logbook (SPEC 23): structured events, JSONL day files, error store, activity counters.
//!
//! The request path only appends to in-memory buffers and a BOUNDED channel; one background thread does all file
//! I/O (a full channel drops file lines, never blocks a request). Everything is redacted by `scrub()` before it
//! is stored: never a body, token, password, barcode, vault id, user id or tunnel address.
use crate::time;
use crate::tracking::now_f;
use parking_lot::Mutex;
use serde_json::{json, Map, Value};
use std::collections::{HashMap, VecDeque};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{sync_channel, Receiver, SyncSender, TrySendError};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

pub const CATS: [&str; 8] = [
    "http", "vault", "sync", "update", "tunnel", "admin", "food", "system",
];
pub const RING_SIZE: usize = 5000;
pub const TEXT_RING: usize = 2000;
pub const KEEP_DAYS: i64 = 14;
pub const FILE_CAP: u64 = 8 * 1024 * 1024;
pub const TOTAL_CAP: u64 = 64 * 1024 * 1024;
pub const MSG_MAX: usize = 500;
pub const TRACE_MAX: usize = 6000;
pub const ERRORS_MAX: usize = 200;

pub fn level_num(l: &str) -> Option<u8> {
    match l {
        "DEBUG" => Some(10),
        "INFO" => Some(20),
        "WARN" => Some(30),
        "ERROR" => Some(40),
        _ => None,
    }
}

// --------------------------------------------------------------------------------------------- redaction
struct Rx {
    product: regex::Regex,
    food_ref: regex::Regex,
    vault: regex::Regex,
    tunnel: regex::Regex,
    scrubs: Vec<(fancy_regex::Regex, &'static str)>,
    seg_id: fancy_regex::Regex,
}

fn rx() -> &'static Rx {
    static R: OnceLock<Rx> = OnceLock::new();
    R.get_or_init(|| Rx {
        product: regex::Regex::new(r"/api/products\S*").expect("rx"),
        food_ref: regex::Regex::new(r"/api/(ingredients|dishes_ref)\S*").expect("rx"),
        vault: regex::Regex::new(r"/api/vault/media/\S*").expect("rx"),
        tunnel: regex::Regex::new(r"(?i)https://[a-z0-9-]+\.trycloudflare\.com").expect("rx"),
        scrubs: vec![
            (fancy_regex::Regex::new(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+").expect("rx"), "Bearer ***"),
            (
                fancy_regex::Regex::new(r#"(?i)(x-admin-token|authorization|x-gymbuddy-device)(['"]?\s*[:=]\s*['"]?)[^\s,'";}]+"#)
                    .expect("rx"),
                "${1}${2}***",
            ),
            (
                fancy_regex::Regex::new(
                    r#"(?i)\b(password|passwd|pw|pin|token|secret|recovery[_-]?\w*|code|key)(['"]?\s*[:=]\s*['"]?)[^\s,'";}&]+"#,
                )
                .expect("rx"),
                "${1}${2}***",
            ),
            (fancy_regex::Regex::new(r"\b[0-9a-fA-F]{32}\b").expect("rx"), "*id*"),
            (
                fancy_regex::Regex::new(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b")
                    .expect("rx"),
                "*id*",
            ),
            (fancy_regex::Regex::new(r"\b\d{8,14}\b").expect("rx"), "*num*"),
            (fancy_regex::Regex::new(r"\b(?=[A-Za-z0-9_-]*\d)[A-Za-z0-9_-]{24,}\b").expect("rx"), "*tok*"),
            (fancy_regex::Regex::new(r"\b[A-Za-z0-9_-]{40,}\b").expect("rx"), "*tok*"),
        ],
        seg_id: fancy_regex::Regex::new(r"^(?=.*\d)[A-Za-z0-9_-]{8,}$|^[0-9a-fA-F-]{16,}$").expect("rx"),
    })
}

/// admin.redact(): barcodes in product paths, food-ref cursors, vault media ids, the tunnel address.
pub fn redact(text: &str) -> String {
    let r = rx();
    let s = r.product.replace_all(text, "/api/products/*");
    let s = r.food_ref.replace_all(&s, "/api/$1/*");
    let s = r.vault.replace_all(&s, "/api/vault/media/*");
    r.tunnel
        .replace_all(&s, "https://*.trycloudflare.com")
        .into_owned()
}

/// Python `<path>` -> `<route template>` for an unmatched path: id-like segments become `*`.
pub fn starred_path(path: &str) -> String {
    let r = rx();
    path.split('/')
        .map(|s| {
            if r.seg_id.is_match(s).unwrap_or(false) {
                "*"
            } else {
                s
            }
        })
        .collect::<Vec<_>>()
        .join("/")
}

/// axum template (`/api/media/:mid`) -> FastAPI style (`/api/media/{mid}`).
pub fn template_of(axum_path: &str) -> String {
    axum_path
        .split('/')
        .map(|s| {
            if let Some(n) = s.strip_prefix(':') {
                format!("{{{n}}}")
            } else if let Some(n) = s.strip_prefix('*') {
                format!("{{{n}}}")
            } else {
                s.to_string()
            }
        })
        .collect::<Vec<_>>()
        .join("/")
}

pub fn cat_of(path: &str) -> &'static str {
    if path.starts_with("/api/vault") {
        "vault"
    } else if path.starts_with("/api/sync") || path.starts_with("/api/auth") {
        "sync"
    } else if path.starts_with("/download") || path.starts_with("/api/version") {
        "update"
    } else if path.starts_with("/admin") || path.starts_with("/control") {
        "admin"
    } else if [
        "/api/products",
        "/api/ingredients",
        "/api/dishes_ref",
        "/api/nutrients",
        "/api/food",
    ]
    .iter()
    .any(|p| path.starts_with(p))
    {
        "food"
    } else {
        "http"
    }
}

// ------------------------------------------------------------------------------------------------ logbook
struct Inflight {
    method: String,
    route: String,
    started_iso: String,
    t0: Instant,
    client_kind: &'static str,
}

#[derive(Default)]
struct Totals {
    requests: u64,
    errors: u64,
    bytes_in: u64,
    bytes_out: u64,
}

#[derive(Default)]
struct State {
    ring: VecDeque<Value>,
    text: VecDeque<String>,
    seq: u64,
    errors: Vec<Map<String, Value>>,
    errors_loaded: bool,
    recent: VecDeque<Value>,
    inflight: HashMap<u64, Inflight>,
    minutes: VecDeque<(i64, u64)>,
    totals: Totals,
    uploads: VecDeque<(f64, u64)>,
    apk: VecDeque<f64>,
}

enum Msg {
    Event(Value),
    FlushErrors,
}

pub struct Logbook {
    dir: PathBuf,
    token_path: PathBuf,
    st: Mutex<State>,
    tx: SyncSender<Msg>,
    rx: Mutex<Option<Receiver<Msg>>>,
    next_id: AtomicU64,
    pub dropped: AtomicU64,
    errors_dirty: std::sync::atomic::AtomicBool,
    tok_cache: Mutex<(Option<Instant>, String)>,
}

pub struct RequestDone<'a> {
    pub method: &'a str,
    pub path: &'a str,
    pub route: &'a str,
    pub status: u16,
    pub ms: u64,
    pub client_kind: &'static str,
    pub bytes_in: u64,
    pub bytes_out: u64,
}

impl Logbook {
    pub fn new(data: &Path) -> Arc<Logbook> {
        let (tx, rx) = sync_channel(20000);
        Arc::new(Logbook {
            dir: data.join("logs"),
            token_path: data.join("admin_token"),
            st: Mutex::new(State::default()),
            tx,
            rx: Mutex::new(Some(rx)),
            next_id: AtomicU64::new(1),
            dropped: AtomicU64::new(0),
            errors_dirty: std::sync::atomic::AtomicBool::new(false),
            tok_cache: Mutex::new((None, String::new())),
        })
    }

    /// Start the background writer thread (once).
    pub fn start_writer(self: &Arc<Self>) {
        let Some(rx) = self.rx.lock().take() else {
            return;
        };
        let lb = self.clone();
        let _ = std::thread::Builder::new()
            .name("gb-logwriter".into())
            .spawn(move || lb.write_loop(rx));
    }

    fn admin_token(&self) -> String {
        let mut c = self.tok_cache.lock();
        if c.0
            .map(|t| t.elapsed() > Duration::from_secs(5))
            .unwrap_or(true)
        {
            let v = crate::util::read_text_sig(&self.token_path)
                .map(|s| s.trim().to_string())
                .unwrap_or_default();
            *c = (
                Some(Instant::now()),
                if v.len() > 8 { v } else { String::new() },
            );
        }
        c.1.clone()
    }

    /// The full redaction of SPEC 23 (redact + admin token + token/id/barcode patterns).
    pub fn scrub(&self, text: &str) -> String {
        let mut s = redact(text);
        let tok = self.admin_token();
        if !tok.is_empty() {
            s = s.replace(&tok, "***");
        }
        for (r, rep) in &rx().scrubs {
            s = match r.replace_all(&s, *rep) {
                std::borrow::Cow::Borrowed(_) => s,
                std::borrow::Cow::Owned(o) => o,
            };
        }
        s
    }

    /// Route template for logging: the matched template, else the starred + scrubbed path (<=120 chars).
    pub fn route_of(&self, template: Option<&str>, path: &str) -> String {
        match template {
            Some(t) => t.to_string(),
            None => crate::util::cut(&self.scrub(&starred_path(path)), 120),
        }
    }

    /// Record one event (message scrubbed). Never blocks, never fails.
    pub fn emit(&self, level: &str, cat: &str, msg: &str) {
        self.emit_full(level, cat, msg, false, Map::new());
    }

    /// Record one event with extra keys; `trusted` skips the scrub (messages built from templates only).
    pub fn emit_full(
        &self,
        level: &str,
        cat: &str,
        msg: &str,
        trusted: bool,
        extra: Map<String, Value>,
    ) {
        let level = if level_num(level).is_some() {
            level
        } else {
            "INFO"
        };
        let cat = if CATS.contains(&cat) { cat } else { "system" };
        let m = if trusted {
            msg.to_string()
        } else {
            self.scrub(msg)
        };
        let m = crate::util::cut(&m, MSG_MAX);
        let ts = time::iso_millis(&time::now());
        let mut ev = Map::new();
        ev.insert("seq".into(), json!(0));
        ev.insert("ts".into(), json!(ts));
        ev.insert("level".into(), json!(level));
        ev.insert("cat".into(), json!(cat));
        ev.insert("msg".into(), json!(m));
        for (k, v) in extra {
            if !v.is_null() {
                ev.insert(k, v);
            }
        }
        let ev = {
            let mut st = self.st.lock();
            st.seq += 1;
            ev.insert("seq".into(), json!(st.seq));
            let ev = Value::Object(ev);
            st.ring.push_back(ev.clone());
            if st.ring.len() > RING_SIZE {
                st.ring.pop_front();
            }
            st.text
                .push_back(format!("{} {} gymbuddy: {}", ts, level, m));
            if st.text.len() > TEXT_RING {
                st.text.pop_front();
            }
            ev
        };
        if let Err(TrySendError::Full(_)) = self.tx.try_send(Msg::Event(ev)) {
            self.dropped.fetch_add(1, Ordering::Relaxed);
        }
    }

    /// A request started (not for /admin or /control). Returns an id for `finish`.
    pub fn begin(&self, method: &str, route: &str, client_kind: &'static str) -> u64 {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let mut st = self.st.lock();
        st.inflight.insert(
            id,
            Inflight {
                method: method.to_string(),
                route: route.to_string(),
                started_iso: time::iso_millis(&time::now()),
                t0: Instant::now(),
                client_kind,
            },
        );
        if st.inflight.len() > 500 {
            if let Some(k) = st.inflight.keys().min().copied() {
                st.inflight.remove(&k);
            }
        }
        id
    }

    /// A request ended: counters + the http event (SPEC 23 levels/categories).
    pub fn finish(&self, id: Option<u64>, d: RequestDone<'_>) {
        let is_admin = {
            let p = d.path.to_ascii_lowercase();
            let p = p.trim_start_matches('/');
            p.starts_with("admin") || p.starts_with("control")
        };
        if let Some(id) = id {
            self.st.lock().inflight.remove(&id);
        }
        let mut extra = Map::new();
        extra.insert("route".into(), json!(d.route));
        extra.insert("status".into(), json!(d.status));
        extra.insert("ms".into(), json!(d.ms));
        extra.insert("client_kind".into(), json!(d.client_kind));
        if is_admin {
            if d.method != "GET" || d.status >= 400 {
                let lvl = if d.status >= 400 { "WARN" } else { "INFO" };
                self.emit_full(
                    lvl,
                    "admin",
                    &format!("{} {} {}", d.method, d.route, d.status),
                    false,
                    extra,
                );
            }
            return;
        }
        let now = now_f();
        {
            let mut st = self.st.lock();
            st.totals.requests += 1;
            if d.status >= 500 {
                st.totals.errors += 1;
            }
            st.totals.bytes_in += d.bytes_in;
            st.totals.bytes_out += d.bytes_out;
            let m = (now / 60.0) as i64;
            match st.minutes.back_mut() {
                Some(last) if last.0 == m => last.1 += 1,
                _ => {
                    st.minutes.push_back((m, 1));
                    if st.minutes.len() > 30 {
                        st.minutes.pop_front();
                    }
                }
            }
            st.recent.push_back(
                json!({"ts": time::iso_millis(&time::now()), "method": d.method, "route": d.route,
                "status": d.status, "ms": d.ms, "bytes_in": d.bytes_in, "bytes_out": d.bytes_out,
                "client_kind": d.client_kind}),
            );
            if st.recent.len() > 100 {
                st.recent.pop_front();
            }
            if (d.method == "POST" || d.method == "PUT")
                && d.path.starts_with("/api/vault")
                && d.status > 0
                && d.status < 300
                && d.bytes_in > 0
            {
                st.uploads.push_back((now, d.bytes_in));
                if st.uploads.len() > 100_000 {
                    st.uploads.pop_front();
                }
            }
            if d.method == "GET"
                && d.path.starts_with("/download/")
                && (d.status == 200 || d.status == 206)
            {
                st.apk.push_back(now);
                if st.apk.len() > 100_000 {
                    st.apk.pop_front();
                }
            }
        }
        let mut lvl = if d.status >= 500 {
            "ERROR"
        } else if d.status >= 400 {
            "WARN"
        } else {
            "INFO"
        };
        if d.path == "/api/health" && d.status < 400 {
            lvl = "DEBUG";
        }
        extra.insert("bytes_in".into(), json!(d.bytes_in));
        extra.insert("bytes_out".into(), json!(d.bytes_out));
        let msg = format!("{} {} {} {}ms", d.method, d.route, d.status, d.ms);
        self.emit_full(lvl, cat_of(d.path), &msg, true, extra);
    }

    /// `/admin/logs`: (events, next_seq, text lines). `min_level` already validated.
    pub fn query(
        &self,
        n: usize,
        min_level: u8,
        cat: Option<&str>,
        since: u64,
        q: Option<&str>,
    ) -> (Vec<Value>, u64, Vec<String>) {
        let n = n.clamp(1, 2000);
        let ql = q.unwrap_or("").to_lowercase();
        let st = self.st.lock();
        let out: Vec<Value> = st
            .ring
            .iter()
            .filter(|e| {
                let seq = e.get("seq").and_then(|x| x.as_u64()).unwrap_or(0);
                let lvl = e
                    .get("level")
                    .and_then(|x| x.as_str())
                    .and_then(level_num)
                    .unwrap_or(0);
                let c = e.get("cat").and_then(|x| x.as_str()).unwrap_or("");
                let msg = e
                    .get("msg")
                    .and_then(|x| x.as_str())
                    .unwrap_or("")
                    .to_lowercase();
                let route = e
                    .get("route")
                    .and_then(|x| x.as_str())
                    .unwrap_or("")
                    .to_lowercase();
                seq > since
                    && lvl >= min_level
                    && cat.map(|x| x == c).unwrap_or(true)
                    && (ql.is_empty() || msg.contains(&ql) || route.contains(&ql))
            })
            .cloned()
            .collect();
        let start = out.len().saturating_sub(n);
        let lines: Vec<String> = st.text.iter().rev().take(n).rev().cloned().collect();
        (out[start..].to_vec(), st.seq, lines)
    }

    // ------------------------------------------------------------------------------------------ errors
    fn load_errors(&self, st: &mut State) {
        if st.errors_loaded {
            return;
        }
        st.errors_loaded = true;
        if let Some(m) = crate::util::read_json_object(&self.dir.join("errors.json")) {
            if let Some(Value::Array(a)) = m.get("errors") {
                for e in a {
                    if let Value::Object(o) = e {
                        if o.get("id").and_then(|x| x.as_str()).is_some() {
                            st.errors.push(o.clone());
                        }
                    }
                }
            }
        }
    }

    /// An unhandled error: grouped by fingerprint sha1(type|route|origin)[:16]; a repeat re-opens it.
    pub fn capture_error(&self, kind: &str, message: &str, route: &str, status: u16, cat: &str) {
        let fp = crate::util::sha1_hex(format!("{kind}|{route}|-"))[..16].to_string();
        let msg = crate::util::cut(&self.scrub(&format!("{kind}: {message}")), MSG_MAX);
        let trace = {
            let t = self.scrub(&format!("{kind}: {message}\n  at route {route}"));
            let chars: Vec<char> = t.chars().collect();
            chars[chars.len().saturating_sub(TRACE_MAX)..]
                .iter()
                .collect::<String>()
        };
        let now = time::iso_millis(&time::now());
        let count;
        {
            let mut st = self.st.lock();
            self.load_errors(&mut st);
            if let Some(rec) = st
                .errors
                .iter_mut()
                .find(|e| e.get("fingerprint").and_then(|x| x.as_str()) == Some(&fp))
            {
                let c = rec.get("count").and_then(|x| x.as_u64()).unwrap_or(0) + 1;
                rec.insert("last_seen".into(), json!(now));
                rec.insert("count".into(), json!(c));
                rec.insert("message".into(), json!(msg));
                rec.insert("trace".into(), json!(trace));
                rec.insert("acked".into(), json!(false));
                count = c;
            } else {
                let mut rec = Map::new();
                for (k, v) in [
                    ("id", json!(fp)),
                    ("fingerprint", json!(fp)),
                    ("first_seen", json!(now)),
                    ("last_seen", json!(now)),
                    ("count", json!(1)),
                    ("level", json!("ERROR")),
                    ("cat", json!(cat)),
                    ("message", json!(msg)),
                    ("route", json!(route)),
                    ("status", json!(status)),
                    ("acked", json!(false)),
                    ("trace", json!(trace)),
                ] {
                    rec.insert(k.into(), v);
                }
                st.errors.push(rec);
                if st.errors.len() > ERRORS_MAX {
                    st.errors.sort_by(|a, b| {
                        let x = a.get("last_seen").and_then(|v| v.as_str()).unwrap_or("");
                        let y = b.get("last_seen").and_then(|v| v.as_str()).unwrap_or("");
                        x.cmp(y)
                    });
                    let extra = st.errors.len() - ERRORS_MAX;
                    st.errors.drain(0..extra);
                }
                count = 1;
            }
        }
        self.errors_dirty.store(true, Ordering::Relaxed);
        let mut extra = Map::new();
        extra.insert(
            "route".into(),
            if route.is_empty() {
                Value::Null
            } else {
                json!(route)
            },
        );
        extra.insert("status".into(), json!(status));
        let r = if route.is_empty() { "-" } else { route };
        self.emit_full(
            "ERROR",
            cat,
            &format!("{kind} on {r} (count {count})"),
            false,
            extra,
        );
        let _ = self.tx.try_send(Msg::FlushErrors);
    }

    pub fn errors_list(&self) -> Value {
        let mut st = self.st.lock();
        self.load_errors(&mut st);
        let mut rows: Vec<&Map<String, Value>> = st.errors.iter().collect();
        rows.sort_by(|a, b| {
            let x = a.get("last_seen").and_then(|v| v.as_str()).unwrap_or("");
            let y = b.get("last_seen").and_then(|v| v.as_str()).unwrap_or("");
            y.cmp(x)
        });
        let unacked = rows
            .iter()
            .filter(|e| !e.get("acked").and_then(|x| x.as_bool()).unwrap_or(false))
            .count();
        let out: Vec<Value> = rows
            .iter()
            .map(|e| {
                let mut m = (*e).clone();
                m.remove("trace");
                Value::Object(m)
            })
            .collect();
        json!({"errors": out, "unacked": unacked})
    }

    pub fn error_get(&self, eid: &str) -> Option<Value> {
        let mut st = self.st.lock();
        self.load_errors(&mut st);
        st.errors
            .iter()
            .find(|e| e.get("id").and_then(|x| x.as_str()) == Some(eid))
            .map(|e| Value::Object(e.clone()))
    }

    pub fn error_ack(&self, eid: &str) -> bool {
        let found = {
            let mut st = self.st.lock();
            self.load_errors(&mut st);
            match st
                .errors
                .iter_mut()
                .find(|e| e.get("id").and_then(|x| x.as_str()) == Some(eid))
            {
                Some(e) => {
                    e.insert("acked".into(), json!(true));
                    true
                }
                None => false,
            }
        };
        if found {
            self.errors_dirty.store(true, Ordering::Relaxed);
            let _ = self.tx.try_send(Msg::FlushErrors);
        }
        found
    }

    pub fn errors_ack_all(&self) -> u64 {
        let mut n = 0;
        {
            let mut st = self.st.lock();
            self.load_errors(&mut st);
            for e in st.errors.iter_mut() {
                if !e.get("acked").and_then(|x| x.as_bool()).unwrap_or(false) {
                    e.insert("acked".into(), json!(true));
                    n += 1;
                }
            }
        }
        self.errors_dirty.store(true, Ordering::Relaxed);
        let _ = self.tx.try_send(Msg::FlushErrors);
        n
    }

    /// `/admin/activity` (the caller supplies the tunnel state).
    pub fn activity(&self, tunnel_state: &str) -> Value {
        let now = now_f();
        let mut st = self.st.lock();
        let inflight: Vec<Value> = st
            .inflight
            .iter()
            .map(|(k, v)| {
                json!({"id": format!("{:08x}", k), "method": v.method, "route": v.route, "started": v.started_iso,
                       "elapsed_ms": v.t0.elapsed().as_millis() as u64, "client_kind": v.client_kind, "bytes_in": 0})
            })
            .collect();
        let recent: Vec<Value> = st.recent.iter().rev().cloned().collect();
        let cur = (now / 60.0) as i64;
        let have: HashMap<i64, u64> = st.minutes.iter().copied().collect();
        let per_minute: Vec<u64> = (0..30)
            .map(|i| *have.get(&(cur - 29 + i)).unwrap_or(&0))
            .collect();
        let hour = now - 3600.0;
        while st.uploads.front().map(|u| u.0 < hour).unwrap_or(false) {
            st.uploads.pop_front();
        }
        while st.apk.front().map(|t| *t < hour).unwrap_or(false) {
            st.apk.pop_front();
        }
        let up_b: u64 = st.uploads.iter().map(|u| u.1).sum();
        json!({"in_flight": inflight, "recent": recent, "per_minute": per_minute,
               "totals": {"requests": st.totals.requests, "errors": st.totals.errors,
                          "bytes_in": st.totals.bytes_in, "bytes_out": st.totals.bytes_out},
               "uploads": {"vault_bytes_last_hour": up_b, "vault_items_last_hour": st.uploads.len()},
               "jobs": {"tunnel": {"state": tunnel_state}, "apk_downloads_last_hour": st.apk.len()}})
    }

    // ------------------------------------------------------------------------------------------ writer
    fn flush_errors(&self) {
        if !self.errors_dirty.swap(false, Ordering::Relaxed) {
            return;
        }
        let payload = {
            let st = self.st.lock();
            let rows: Vec<Value> = st.errors.iter().map(|e| Value::Object(e.clone())).collect();
            crate::pyjson::dumps_utf8(&json!({ "errors": rows }))
        };
        let _ = std::fs::create_dir_all(&self.dir);
        let tmp = self
            .dir
            .join(format!("errors.{}.tmp", crate::util::token_hex(4)));
        let ok = std::fs::write(&tmp, payload.as_bytes())
            .and_then(|_| std::fs::rename(&tmp, self.dir.join("errors.json")));
        if ok.is_err() {
            let _ = std::fs::remove_file(&tmp);
            self.errors_dirty.store(true, Ordering::Relaxed);
        }
    }

    fn prune(&self) {
        let Ok(rd) = std::fs::read_dir(&self.dir) else {
            return;
        };
        let mut files: Vec<PathBuf> = rd
            .flatten()
            .map(|e| e.path())
            .filter(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .map(|n| n.starts_with("events-") && n.ends_with(".jsonl"))
                    .unwrap_or(false)
            })
            .collect();
        files.sort();
        let cutoff = time::utc_day(&(time::now() - chrono::Duration::days(KEEP_DAYS)));
        files.retain(|f| {
            let day = f
                .file_stem()
                .and_then(|n| n.to_str())
                .unwrap_or("")
                .trim_start_matches("events-")
                .to_string();
            if day < cutoff {
                let _ = std::fs::remove_file(f);
                false
            } else {
                true
            }
        });
        let mut total: u64 = files
            .iter()
            .filter_map(|f| std::fs::metadata(f).ok())
            .map(|m| m.len())
            .sum();
        while total > TOTAL_CAP && files.len() > 1 {
            let f = files.remove(0);
            total = total.saturating_sub(std::fs::metadata(&f).map(|m| m.len()).unwrap_or(0));
            let _ = std::fs::remove_file(&f);
        }
    }

    fn write_loop(self: Arc<Self>, rx: Receiver<Msg>) {
        let mut last_prune: Option<Instant> = None;
        let mut sizes: HashMap<String, u64> = HashMap::new();
        loop {
            let first = match rx.recv() {
                Ok(m) => m,
                Err(_) => return,
            };
            std::thread::sleep(Duration::from_millis(50));
            let mut batch = vec![first];
            while batch.len() < 500 {
                match rx.try_recv() {
                    Ok(m) => batch.push(m),
                    Err(_) => break,
                }
            }
            let _ = std::fs::create_dir_all(&self.dir);
            let mut by_day: Vec<(String, Vec<String>)> = Vec::new();
            for m in batch {
                if let Msg::Event(ev) = m {
                    let day = ev
                        .get("ts")
                        .and_then(|x| x.as_str())
                        .map(|s| s[..10.min(s.len())].to_string())
                        .unwrap_or_default();
                    let line = serde_json::to_string(&ev).unwrap_or_default() + "\n";
                    match by_day.iter_mut().find(|(d, _)| *d == day) {
                        Some((_, v)) => v.push(line),
                        None => by_day.push((day, vec![line])),
                    }
                }
            }
            for (day, lines) in by_day {
                let f = self.dir.join(format!("events-{day}.jsonl"));
                let mut size = *sizes
                    .entry(day.clone())
                    .or_insert_with(|| std::fs::metadata(&f).map(|m| m.len()).unwrap_or(0));
                let mut buf = String::new();
                for line in lines {
                    if size + line.len() as u64 > FILE_CAP {
                        continue;
                    }
                    size += line.len() as u64;
                    buf.push_str(&line);
                }
                if !buf.is_empty() {
                    if let Ok(mut fh) = std::fs::OpenOptions::new()
                        .create(true)
                        .append(true)
                        .open(&f)
                    {
                        let _ = fh.write_all(buf.as_bytes());
                    }
                }
                sizes.insert(day, size);
            }
            if last_prune
                .map(|t| t.elapsed() > Duration::from_secs(600))
                .unwrap_or(true)
            {
                last_prune = Some(Instant::now());
                sizes.clear();
                self.prune();
            }
            self.flush_errors();
        }
    }

    /// Wait (briefly) until the writer drained what was queued (shutdown).
    pub fn flush(&self) {
        let _ = self.tx.try_send(Msg::FlushErrors);
        std::thread::sleep(Duration::from_millis(150));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn redaction() {
        assert_eq!(
            redact("GET /api/products/12345678/photo/x"),
            "GET /api/products/*"
        );
        assert_eq!(
            starred_path("/api/media/0cf1a9ca-a94d-4482"),
            "/api/media/*"
        );
        assert_eq!(template_of("/api/media/:mid"), "/api/media/{mid}");
    }
}
