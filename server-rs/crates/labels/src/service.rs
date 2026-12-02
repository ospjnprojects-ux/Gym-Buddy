//! The label job service (port of labels.py `LabelService`): queue file, settings, the runner loop, the worker
//! subprocess and the label.json outputs. Everything it knows lives in files (queue + label.json), shared with the
//! Python CLI / MCP. All file work runs on the blocking pool; the runner is one tokio task.
use crate::parse;
use gb_core::gs1;
use gb_core::prelude::*;
use gb_core::time;
use parking_lot::Mutex;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::{watch, Notify};

pub const KINDS: [&str; 2] = ["read", "cutout"];
pub const LABEL_ROLES: [&str; 2] = ["nutrition", "ingredients"];
pub const HISTORY_KEEP: usize = 200;
pub const QUEUE_MAX: usize = 1000;
pub const WEBP_MAX: u64 = 25 * 1024 * 1024;
pub const ENGINE_MISSING: &str =
    "the label engine (its Python venv) was not found; see docs/SETUP.md, labels.python";
/// Python `labels.config()` numeric keys with their limits and defaults.
const NUMS: [(&str, f64, f64, i64); 8] = [
    ("min_free_mb_read", 0.0, 64000.0, 1500),
    ("min_free_mb_cutout", 0.0, 64000.0, 1200),
    ("timeout_s", 10.0, 7200.0, 600),
    ("threads", 0.0, 64.0, 2),
    ("start_delay_s", 0.0, 3600.0, 20),
    ("backoff_first_s", 1.0, 3600.0, 30),
    ("backoff_max_s", 1.0, 86400.0, 900),
    ("busy_wait_s", 1.0, 3600.0, 30),
];
/// Windows priority classes.
#[cfg(windows)]
fn priority_class(p: &str) -> u32 {
    match p {
        "idle" => 0x0000_0040,
        "normal" => 0x0000_0020,
        _ => 0x0000_4000, // below_normal
    }
}

pub fn now_f() -> f64 {
    gb_core::tracking::now_f()
}

/// `2026-11-03T10:11:12Z` for an epoch float (Python `_iso`).
pub fn iso_at(ts: f64) -> String {
    time::iso_secs(&time::from_unix_f64(ts))
}

fn log(st: &AppState, level: &str, msg: &str) {
    st.logbook.emit(level, "system", msg);
}

// ------------------------------------------------------------------------------------------ settings
#[derive(Clone, Debug)]
pub struct Cfg {
    pub python: Option<PathBuf>,
    pub model_home: Option<PathBuf>,
    /// numeric settings as given (int or float JSON numbers)
    pub nums: Map<String, Value>,
    pub priority: String,
    pub auto_queue: bool,
}

impl Cfg {
    pub fn num(&self, k: &str) -> f64 {
        self.nums.get(k).and_then(|v| v.as_f64()).unwrap_or(0.0)
    }
    pub fn raw(&self, k: &str) -> Value {
        self.nums.get(k).cloned().unwrap_or(Value::Null)
    }
}

fn venv_python() -> PathBuf {
    if cfg!(windows) {
        Path::new("Scripts").join("python.exe")
    } else {
        Path::new("bin").join("python")
    }
}

/// DEFAULTS merged with settings.json "labels" (bad values are ignored, never fatal).
pub fn config(st: &AppState) -> Cfg {
    let repo = st.cfg.repo_root.clone();
    let bench = repo.as_ref().map(|r| r.join("tools").join("label_bench"));
    let mut c = Cfg {
        python: bench.as_ref().map(|b| b.join(".venv").join(venv_python())),
        model_home: bench.as_ref().map(|b| b.join("models")),
        nums: NUMS
            .iter()
            .map(|(k, _, _, d)| (k.to_string(), json!(d)))
            .collect(),
        priority: "below_normal".into(),
        auto_queue: false,
    };
    let raw = st.label_settings();
    for k in ["python", "model_home"] {
        if let Some(Value::String(s)) = raw.get(k) {
            let s = parse::py_strip(s);
            if !s.is_empty() {
                let p = PathBuf::from(s);
                let v = if p.is_absolute() {
                    Some(p)
                } else {
                    repo.as_ref().map(|r| r.join(p))
                };
                if k == "python" {
                    c.python = v;
                } else {
                    c.model_home = v;
                }
            }
        }
    }
    for (k, lo, hi, _) in NUMS {
        if let Some(Value::Number(n)) = raw.get(k) {
            if let Some(f) = n.as_f64() {
                if lo <= f && f <= hi {
                    c.nums.insert(k.to_string(), Value::Number(n.clone()));
                }
            }
        }
    }
    if let Some(Value::String(p)) = raw.get("priority") {
        if matches!(p.as_str(), "below_normal" | "idle" | "normal") {
            c.priority = p.clone();
        }
    }
    if let Some(Value::Bool(b)) = raw.get("auto_queue") {
        c.auto_queue = *b;
    }
    c
}

// ------------------------------------------------------------------------------------------ files
/// `json.dumps(d, ensure_ascii=False, indent=1)` written atomically via `.<name>.<hex>.part`.
pub fn write_json(path: &Path, d: &Value) -> std::io::Result<()> {
    let mut buf = Vec::new();
    let fmt = serde_json::ser::PrettyFormatter::with_indent(b" ");
    let mut ser = serde_json::Serializer::with_formatter(&mut buf, fmt);
    serde::Serialize::serialize(d, &mut ser).map_err(std::io::Error::other)?;
    util::write_atomic(path, &buf)
}

/// A JSON object file, None when missing / invalid / not an object.
pub fn read_json(path: &Path) -> Option<Map<String, Value>> {
    util::read_json_object(path)
}

pub fn is_webp(data: &[u8]) -> bool {
    data.len() >= 12 && &data[..4] == b"RIFF" && &data[8..12] == b"WEBP"
}

fn obj(v: Option<&Value>) -> Map<String, Value> {
    match v {
        Some(Value::Object(m)) => m.clone(),
        _ => Map::new(),
    }
}

// ------------------------------------------------------------------------------------------ queue
pub struct Queue {
    pub jobs: Vec<Map<String, Value>>,
    pub history: Vec<Map<String, Value>>,
}

fn s_of<'a>(j: &'a Map<String, Value>, k: &str) -> &'a str {
    j.get(k).and_then(|v| v.as_str()).unwrap_or("")
}

fn f_of(j: &Map<String, Value>, k: &str) -> f64 {
    j.get(k).and_then(|v| v.as_f64()).unwrap_or(0.0)
}

fn i_of(j: &Map<String, Value>, k: &str) -> i64 {
    j.get(k)
        .and_then(|v| v.as_f64())
        .map(|f| f as i64)
        .unwrap_or(0)
}

/// An internal job failure kind.
#[derive(Debug)]
pub enum JobErr {
    /// a failure with a plain reason (never a host path)
    Failed(String),
    /// the server is stopping: back to the queue
    Interrupted,
}

impl From<ApiError> for JobErr {
    fn from(_: ApiError) -> Self {
        JobErr::Failed("the server could not process the result (internal error)".into())
    }
}

pub enum Step {
    DeferredBusy,
    DeferredRam,
    Run(Box<(Map<String, Value>, Cfg)>),
}

pub struct Svc {
    pub data: PathBuf,
    pub products: PathBuf,
    pub queue_path: PathBuf,
    pub work_dir: PathBuf,
    pub worker_script: Option<PathBuf>,
    lock: Mutex<()>,
    recovered: AtomicBool,
    pub wake: Notify,
    stop_tx: watch::Sender<bool>,
    task: Mutex<Option<tokio::task::JoinHandle<()>>>,
}

impl Svc {
    pub fn new(st: &AppState) -> Svc {
        let data = st.cfg.data.clone();
        let (stop_tx, _) = watch::channel(false);
        Svc {
            products: data.join("products"),
            queue_path: data.join("labels_queue.json"),
            work_dir: data.join("labels_work"),
            worker_script: st.cfg.repo_path("server/label_worker.py"),
            data,
            lock: Mutex::new(()),
            recovered: AtomicBool::new(false),
            wake: Notify::new(),
            stop_tx,
            task: Mutex::new(None),
        }
    }

    pub fn photo(&self, barcode: &str, role: &str) -> Option<PathBuf> {
        gs1::photo_file(&self.data, barcode, role)
    }

    pub fn label_path(&self, barcode: &str) -> PathBuf {
        self.products.join(barcode).join("label.json")
    }

    pub fn read_label(&self, barcode: &str) -> Option<Map<String, Value>> {
        read_json(&self.label_path(barcode))
    }

    fn write_label(&self, barcode: &str, lab: Map<String, Value>) -> std::io::Result<()> {
        write_json(&self.label_path(barcode), &Value::Object(lab))
    }

    pub fn load(&self) -> Queue {
        let q = read_json(&self.queue_path).unwrap_or_default();
        let list = |k: &str| -> Vec<Map<String, Value>> {
            match q.get(k) {
                Some(Value::Array(a)) => a.iter().filter_map(|j| j.as_object().cloned()).collect(),
                _ => Vec::new(),
            }
        };
        Queue {
            jobs: list("jobs"),
            history: list("history"),
        }
    }

    pub fn save(&self, q: &mut Queue) -> std::io::Result<()> {
        if q.history.len() > HISTORY_KEEP {
            let cut = q.history.len() - HISTORY_KEEP;
            q.history.drain(..cut);
        }
        let d = json!({"version": 1, "jobs": q.jobs, "history": q.history});
        write_json(&self.queue_path, &d)
    }

    /// At start: a job that was running when the server stopped goes back to the queue (resumed).
    pub fn recover(&self, st: &AppState) -> usize {
        let n = {
            let _g = self.lock.lock();
            let mut q = self.load();
            let mut n = 0;
            for j in q.jobs.iter_mut() {
                if s_of(j, "state") == "running" {
                    j.insert("state".into(), json!("queued"));
                    j.insert("started_at".into(), Value::Null);
                    j.insert("not_before".into(), json!(0));
                    j.insert("note".into(), json!("resumed after a server restart"));
                    n += 1;
                }
            }
            if n > 0 {
                let _ = self.save(&mut q);
            }
            self.recovered.store(true, Ordering::SeqCst);
            n
        };
        if n > 0 {
            log(
                st,
                "INFO",
                &format!("label jobs: {n} interrupted job(s) resumed"),
            );
        }
        n
    }

    fn can_run(&self, barcode: &str, kind: &str) -> Option<&'static str> {
        if kind == "read" {
            if LABEL_ROLES.iter().any(|r| self.photo(barcode, r).is_some()) {
                None
            } else {
                Some("no label photo")
            }
        } else if self.photo(barcode, "product").is_some() {
            None
        } else {
            Some("no product photo")
        }
    }

    fn product_dirs(&self) -> Vec<String> {
        let mut v: Vec<String> = match std::fs::read_dir(&self.products) {
            Ok(rd) => rd
                .flatten()
                .filter(|e| e.path().is_dir())
                .filter_map(|e| e.file_name().to_str().map(|s| s.to_string()))
                .filter(|n| util::is_barcode(n))
                .collect(),
            Err(_) => Vec::new(),
        };
        v.sort();
        v
    }

    pub fn candidates(&self, kind: &str) -> Vec<String> {
        self.product_dirs()
            .into_iter()
            .filter(|bc| self.can_run(bc, kind).is_none())
            .collect()
    }

    /// Queue `kind` for one barcode or for every product that has the photos (Python `enqueue`).
    pub fn enqueue(
        &self,
        st: &AppState,
        kind: &str,
        barcode: Option<&str>,
        all: bool,
        source: &str,
    ) -> ApiResult<Value> {
        if !KINDS.contains(&kind) {
            return Err(ApiError::detail(400, "kind must be read or cutout"));
        }
        let has_bc = barcode.map(|b| !b.is_empty()).unwrap_or(false);
        if all == has_bc {
            return Err(ApiError::detail(400, "give either a barcode or all"));
        }
        if let Some(b) = barcode {
            if !util::is_barcode(b) {
                return Err(ApiError::detail(400, "barcode must be 8-14 digits"));
            }
        }
        let targets: Vec<String> = if all {
            self.candidates(kind)
        } else {
            let b = barcode.unwrap_or_default();
            if let Some(why) = self.can_run(b, kind) {
                return Err(ApiError::detail(404, format!("{why} for that product")));
            }
            vec![b.to_string()]
        };
        let (mut queued, mut already, mut skipped) = (Vec::new(), Vec::new(), Vec::new());
        {
            let _g = self.lock.lock();
            let mut q = self.load();
            for bc in targets {
                if q.jobs.iter().any(|j| {
                    s_of(j, "barcode") == bc
                        && s_of(j, "kind") == kind
                        && matches!(s_of(j, "state"), "queued" | "running")
                }) {
                    already.push(bc);
                    continue;
                }
                if q.jobs.len() >= QUEUE_MAX {
                    skipped.push(json!({"barcode": bc, "reason": "the queue is full"}));
                    continue;
                }
                let job = json!({"id": util::token_hex(6), "barcode": bc, "kind": kind, "state": "queued", "source": source,
                    "created_at": iso_at(now_f()), "started_at": null, "finished_at": null, "attempts": 0,
                    "ram_waits": 0, "not_before": 0, "note": null, "reason": null});
                if let Value::Object(m) = job {
                    q.jobs.push(m);
                }
                queued.push(bc);
            }
            if !queued.is_empty() {
                self.save(&mut q)?;
            }
        }
        if !queued.is_empty() {
            log(
                st,
                "INFO",
                &format!("label jobs queued: {} {} ({})", queued.len(), kind, source),
            );
            self.wake.notify_one();
        }
        Ok(json!({"queued": queued, "already_queued": already, "skipped": skipped}))
    }

    fn finish(&self, job_id: &str, state: &str, reason: Option<&str>, note: Option<&str>) {
        let _g = self.lock.lock();
        let mut q = self.load();
        if let Some(i) = q.jobs.iter().position(|j| s_of(j, "id") == job_id) {
            let mut j = q.jobs.remove(i);
            j.insert("state".into(), json!(state));
            j.insert("finished_at".into(), json!(iso_at(now_f())));
            j.insert("reason".into(), json!(reason));
            j.insert("note".into(), json!(note));
            q.history.push(j);
        }
        let _ = self.save(&mut q);
    }

    fn requeue(&self, job_id: &str, note: &str) {
        let _g = self.lock.lock();
        let mut q = self.load();
        for j in q.jobs.iter_mut() {
            if s_of(j, "id") == job_id {
                j.insert("state".into(), json!("queued"));
                j.insert("started_at".into(), Value::Null);
                j.insert("not_before".into(), json!(0));
                j.insert("note".into(), json!(note));
            }
        }
        let _ = self.save(&mut q);
    }

    /// The gate part of Python `run_once`: None = nothing ready.
    pub fn pick(&self, st: &AppState, cfg: Cfg, busy: bool, free: Option<u64>) -> Option<Step> {
        if !self.recovered.load(Ordering::SeqCst) {
            self.recover(st);
        }
        let now = now_f();
        let _g = self.lock.lock();
        let mut q = self.load();
        if q.jobs.iter().any(|j| s_of(j, "state") == "running") {
            return None; // another runner (never expected) holds a job
        }
        let ready: Vec<usize> = (0..q.jobs.len())
            .filter(|&i| {
                s_of(&q.jobs[i], "state") == "queued" && f_of(&q.jobs[i], "not_before") <= now
            })
            .collect();
        if ready.is_empty() {
            return None;
        }
        if busy {
            let nb = now + cfg.num("busy_wait_s");
            for &i in &ready {
                q.jobs[i].insert("not_before".into(), pyjson::float_value(nb));
                q.jobs[i].insert(
                    "note".into(),
                    json!("waiting: phones are syncing with the server"),
                );
            }
            let _ = self.save(&mut q);
            return Some(Step::DeferredBusy);
        }
        let mut pick = None;
        for &i in &ready {
            // FIFO; a job that does not fit in the free RAM waits, a smaller one may go first
            let key = if s_of(&q.jobs[i], "kind") == "read" {
                "min_free_mb_read"
            } else {
                "min_free_mb_cutout"
            };
            let need = cfg.num(key);
            match free {
                None => {
                    pick = Some(i);
                    break;
                }
                Some(f) if f as f64 >= need => {
                    pick = Some(i);
                    break;
                }
                Some(f) => {
                    let j = &mut q.jobs[i];
                    let waits = i_of(j, "ram_waits") + 1;
                    j.insert("ram_waits".into(), json!(waits));
                    let exp = (waits - 1).clamp(0, 20) as i32;
                    let delay =
                        (cfg.num("backoff_first_s") * 2f64.powi(exp)).min(cfg.num("backoff_max_s"));
                    j.insert("not_before".into(), pyjson::float_value(now + delay));
                    j.insert(
                        "note".into(),
                        json!(format!(
                            "waiting for free memory: {} MB free, needs {} MB (next try in {} s)",
                            f,
                            cfg.raw(key),
                            delay as i64
                        )),
                    );
                }
            }
        }
        let Some(i) = pick else {
            let _ = self.save(&mut q);
            return Some(Step::DeferredRam);
        };
        let j = &mut q.jobs[i];
        let attempts = i_of(j, "attempts") + 1;
        j.insert("state".into(), json!("running"));
        j.insert("started_at".into(), json!(iso_at(now)));
        j.insert("not_before".into(), json!(0));
        j.insert("note".into(), Value::Null);
        j.insert("attempts".into(), json!(attempts));
        let job = j.clone();
        let _ = self.save(&mut q);
        Some(Step::Run(Box::new((job, cfg))))
    }

    pub fn mark_failed(&self, job: &Map<String, Value>, reason: &str) {
        let bc = s_of(job, "barcode");
        if !util::is_barcode(bc) || !self.products.join(bc).is_dir() {
            return;
        }
        let mut lab = self.read_label(bc).unwrap_or_else(|| new_label(bc, false));
        let now = iso_at(now_f());
        if s_of(job, "kind") == "read" {
            lab.insert("state".into(), json!("failed"));
            lab.insert("reason".into(), json!(reason));
            lab.insert("failed_at".into(), json!(now));
        } else {
            let mut c = obj(lab.get("cutout"));
            c.insert("state".into(), json!("failed"));
            c.insert("reason".into(), json!(reason));
            c.insert("failed_at".into(), json!(now));
            lab.insert("cutout".into(), Value::Object(c));
            lab.entry("state").or_insert(json!("none"));
        }
        lab.insert("updated_at".into(), json!(now));
        let _ = self.write_label(bc, lab);
    }

    pub fn stopping(&self) -> bool {
        *self.stop_tx.borrow()
    }

    pub fn is_running(&self) -> bool {
        self.task
            .lock()
            .as_ref()
            .map(|t| !t.is_finished())
            .unwrap_or(false)
    }

    pub fn job_view(j: &Map<String, Value>, now: f64) -> Value {
        let g = |k: &str| j.get(k).cloned().unwrap_or(Value::Null);
        let nb = f_of(j, "not_before");
        json!({"id": g("id"), "barcode": g("barcode"), "kind": g("kind"), "state": g("state"), "source": g("source"),
               "created_at": g("created_at"), "started_at": g("started_at"), "finished_at": g("finished_at"),
               "attempts": j.get("attempts").cloned().unwrap_or(json!(0)),
               "ram_waits": j.get("ram_waits").cloned().unwrap_or(json!(0)),
               "waiting_until": if nb > now { json!(iso_at(nb)) } else { Value::Null },
               "note": g("note"), "reason": g("reason")})
    }

    pub fn status(&self, st: &AppState, paths: bool) -> Value {
        let cfg = config(st);
        let now = now_f();
        let q = {
            let _g = self.lock.lock();
            self.load()
        };
        let jobs: Vec<Value> = q.jobs.iter().map(|j| Self::job_view(j, now)).collect();
        let start = q.history.len().saturating_sub(20);
        let hist: Vec<Value> = q.history[start..]
            .iter()
            .rev()
            .map(|j| Self::job_view(j, now))
            .collect();
        let (mut wl, mut wp, mut rr, mut rf, mut cr) = (0, 0, 0, 0, 0);
        let mut mismatch: Vec<String> = Vec::new();
        for bc in self.product_dirs() {
            if LABEL_ROLES.iter().any(|r| self.photo(&bc, r).is_some()) {
                wl += 1;
            }
            if self.photo(&bc, "product").is_some() {
                wp += 1;
            }
            if let Some(lab) = self.read_label(&bc) {
                if lab.is_empty() {
                    continue; // Python: an empty dict is falsy
                }
                match lab.get("state").and_then(|v| v.as_str()) {
                    Some("ready") => rr += 1,
                    Some("failed") => rf += 1,
                    _ => {}
                }
                if lab
                    .get("cutout")
                    .and_then(|c| c.get("state"))
                    .and_then(|v| v.as_str())
                    == Some("ready")
                {
                    cr += 1;
                }
                if lab
                    .get("barcode_check")
                    .and_then(|c| c.get("mismatch"))
                    .map(gb_core::settings::truthy)
                    .unwrap_or(false)
                {
                    mismatch.push(bc.clone());
                }
            }
        }
        let found = cfg.python.as_ref().map(|p| p.is_file()).unwrap_or(false)
            && self
                .worker_script
                .as_ref()
                .map(|p| p.is_file())
                .unwrap_or(false);
        let mut engine = json!({"found": found, "ocr": "rapidocr PP-OCRv6 small (raw photo)", "cutout": "rembg u2net"});
        if paths {
            let p = |x: &Option<PathBuf>| {
                x.as_ref()
                    .map(|p| json!(p.to_string_lossy()))
                    .unwrap_or(Value::Null)
            };
            engine["python"] = p(&cfg.python);
            engine["model_home"] = p(&cfg.model_home);
        }
        let count = |v: &[Value], s: &str| v.iter().filter(|j| j["state"] == s).count();
        json!({"runner": if self.is_running() { "running" } else { "stopped" },
               "engine": engine, "free_ram_mb": gb_core::sysinfo::free_ram_mb(),
               "settings": {"min_free_mb_read": cfg.raw("min_free_mb_read"), "min_free_mb_cutout": cfg.raw("min_free_mb_cutout"),
                            "timeout_s": cfg.raw("timeout_s"), "threads": cfg.raw("threads"), "priority": cfg.priority,
                            "auto_queue": cfg.auto_queue},
               "counts": {"queued": count(&jobs, "queued"), "running": count(&jobs, "running"),
                          "done_recent": count(&hist, "done"), "failed_recent": count(&hist, "failed")},
               "queue": jobs, "recent": hist,
               "products": {"with_label_photos": wl, "with_product_photo": wp, "read_ready": rr, "read_failed": rf,
                            "cutout_ready": cr, "barcode_mismatch": mismatch}})
    }

    pub fn result(&self, barcode: &str) -> ApiResult<Value> {
        if !util::is_barcode(barcode) {
            return Err(ApiError::detail(400, "barcode must be 8-14 digits"));
        }
        let lab = self.read_label(barcode);
        let d = self.products.join(barcode);
        if lab.is_none() && !d.is_dir() {
            return Err(ApiError::detail(404, "no such product"));
        }
        let now = now_f();
        let q = {
            let _g = self.lock.lock();
            self.load()
        };
        let start = q.history.len().saturating_sub(50);
        let mut jobs: Vec<Value> = q
            .jobs
            .iter()
            .chain(q.history[start..].iter())
            .filter(|j| s_of(j, "barcode") == barcode)
            .map(|j| Self::job_view(j, now))
            .collect();
        if jobs.len() > 10 {
            jobs.drain(..jobs.len() - 10);
        }
        let photos: Map<String, Value> = gs1::ROLES
            .iter()
            .map(|r| (r.to_string(), json!(self.photo(barcode, r).is_some())))
            .collect();
        Ok(
            json!({"barcode": barcode, "label": lab, "has_cutout": d.join("cutout.webp").is_file(),
                  "has_clean": d.join("clean.webp").is_file(), "photos": photos, "jobs": jobs}),
        )
    }

    pub fn image(&self, barcode: &str, which: &str) -> Option<PathBuf> {
        if !util::is_barcode(barcode) || !(which == "cutout" || which == "clean") {
            return None;
        }
        let p = self.products.join(barcode).join(format!("{which}.webp"));
        if p.is_file() {
            Some(p)
        } else {
            None
        }
    }
}

fn new_label(bc: &str, with_state_none: bool) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version".into(), json!(1));
    m.insert("barcode".into(), json!(bc));
    if with_state_none {
        m.insert("state".into(), json!("none"));
    }
    m
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> Result<T, JobErr> {
    tokio::task::spawn_blocking(f).await.map_err(|_| {
        JobErr::Failed("the server could not process the result (internal error)".into())
    })
}

// ------------------------------------------------------------------------------------------ runner
impl Svc {
    pub fn start(self: &Arc<Self>, st: &AppState) {
        let mut t = self.task.lock();
        if t.as_ref().map(|h| !h.is_finished()).unwrap_or(false) {
            return;
        }
        let _ = self.stop_tx.send(false);
        let (svc, st) = (self.clone(), st.clone());
        *t = Some(tokio::spawn(async move { svc.run_loop(st).await }));
    }

    pub async fn stop(&self) {
        let _ = self.stop_tx.send(true);
        self.wake.notify_one();
        let h = self.task.lock().take();
        if let Some(h) = h {
            let _ = tokio::time::timeout(Duration::from_secs(10), h).await;
        }
    }

    async fn stopped(&self) {
        let mut rx = self.stop_tx.subscribe();
        let _ = rx.wait_for(|v| *v).await;
    }

    async fn run_loop(self: Arc<Self>, st: AppState) {
        let (svc, st2) = (self.clone(), st.clone());
        if tokio::task::spawn_blocking(move || svc.recover(&st2))
            .await
            .is_err()
        {
            log(&st, "ERROR", "label jobs: could not read the queue");
        }
        let st2 = st.clone();
        let delay = tokio::task::spawn_blocking(move || config(&st2).num("start_delay_s"))
            .await
            .unwrap_or(20.0);
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs_f64(delay.max(0.0))) => {}
            _ = self.stopped() => return,
        }
        while !self.stopping() {
            let r = self.clone().run_once(st.clone()).await;
            if r {
                continue; // a job finished: look for the next one at once
            }
            tokio::select! {
                _ = self.wake.notified() => {}
                _ = tokio::time::sleep(Duration::from_secs(5)) => {}
                _ = self.stopped() => break,
            }
        }
    }

    /// One step. true when a job ran to an end (done or failed).
    pub async fn run_once(self: Arc<Self>, st: AppState) -> bool {
        let busy = st.clients.phones_busy(20.0);
        let free = gb_core::sysinfo::free_ram_mb();
        let (svc, st2) = (self.clone(), st.clone());
        let step = match tokio::task::spawn_blocking(move || {
            let cfg = config(&st2);
            svc.pick(&st2, cfg, busy, free)
        })
        .await
        {
            Ok(s) => s,
            Err(_) => {
                log(&st, "ERROR", "label runner step failed");
                return false;
            }
        };
        let Some(Step::Run(run)) = step else {
            return false;
        };
        let (job, cfg) = *run;
        let id = s_of(&job, "id").to_string();
        let kind = s_of(&job, "kind").to_string();
        log(&st, "INFO", &format!("label job {id} started ({kind})"));
        let t0 = Instant::now();
        // the job body runs in its own task: a bug (panic) there fails the job, never the runner
        let (svc, st2, job2) = (self.clone(), st.clone(), job.clone());
        let res = tokio::spawn(async move {
            if kind == "read" {
                svc.do_read(&st2, &job2, &cfg).await
            } else {
                svc.do_cutout(&st2, &job2, &cfg).await
            }
        })
        .await
        .unwrap_or_else(|_| {
            Err(JobErr::Failed(
                "the server could not process the result (panic)".into(),
            ))
        });
        let secs = t0.elapsed().as_secs_f64();
        let svc = self.clone();
        let st2 = st.clone();
        let ended = tokio::task::spawn_blocking(move || match res {
            Ok(()) => {
                svc.finish(&id, "done", None, Some(&format!("{:.1} s", secs)));
                log(
                    &st2,
                    "INFO",
                    &format!("label job {id} done in {:.1} s", secs),
                );
                true
            }
            Err(JobErr::Interrupted) => {
                svc.requeue(&id, "interrupted by a server stop; will run again");
                log(
                    &st2,
                    "INFO",
                    &format!("label job {id} interrupted; back in the queue"),
                );
                false
            }
            Err(JobErr::Failed(reason)) => {
                svc.mark_failed(&job, &reason);
                svc.finish(&id, "failed", Some(&reason), None);
                // the reason is a fixed text or the worker's plain words: scrubbed by the logbook, never a barcode
                log(&st2, "WARN", &format!("label job {id} failed: {reason}"));
                true
            }
        })
        .await
        .unwrap_or(false);
        ended
    }

    // -------------------------------------------------------------------------------------- subprocess
    /// Run the worker for one job: (result.json, work dir).
    async fn spawn_worker(
        &self,
        spec: Map<String, Value>,
        cfg: &Cfg,
        job_id: &str,
    ) -> Result<(Map<String, Value>, PathBuf), JobErr> {
        let py = match &cfg.python {
            Some(p) if p.is_file() => p.clone(),
            _ => return Err(JobErr::Failed(ENGINE_MISSING.into())),
        };
        let script = match &self.worker_script {
            Some(p) if p.is_file() => p.clone(),
            _ => return Err(JobErr::Failed("the label worker script is missing".into())),
        };
        let work = self.work_dir.join(job_id);
        let threads = cfg.num("threads") as i64;
        let mut spec = spec;
        spec.insert(
            "result_path".into(),
            json!(work.join("result.json").to_string_lossy()),
        );
        spec.insert("out_dir".into(), json!(work.to_string_lossy()));
        spec.insert(
            "model_home".into(),
            cfg.model_home
                .as_ref()
                .map(|p| json!(p.to_string_lossy()))
                .unwrap_or(Value::Null),
        );
        spec.insert("threads".into(), json!(threads));
        let w2 = work.clone();
        let files = blocking(move || -> std::io::Result<(std::fs::File, std::fs::File)> {
            let _ = std::fs::remove_dir_all(&w2);
            std::fs::create_dir_all(&w2)?;
            std::fs::write(w2.join("job.json"), pyjson::dumps(&Value::Object(spec)))?;
            Ok((
                std::fs::File::create(w2.join("stdout.txt"))?,
                std::fs::File::create(w2.join("stderr.txt"))?,
            ))
        })
        .await?
        .map_err(|_| JobErr::Failed("the label job could not prepare its work folder".into()))?;
        let mut cmd = if cfg!(windows) || cfg.priority == "normal" {
            tokio::process::Command::new(&py)
        } else {
            let mut c = tokio::process::Command::new("nice");
            c.arg("-n")
                .arg(if cfg.priority == "idle" { "19" } else { "10" })
                .arg(&py);
            c
        };
        cmd.arg("-I").arg(&script).arg(work.join("job.json"));
        cmd.current_dir(&work)
            .stdin(std::process::Stdio::null())
            .stdout(files.0)
            .stderr(files.1)
            .kill_on_drop(true);
        cmd.env_clear();
        for (k, v) in std::env::vars_os() {
            if !k.to_string_lossy().to_uppercase().starts_with("PYTHON") {
                cmd.env(k, v);
            }
        }
        if threads != 0 {
            cmd.env("OMP_NUM_THREADS", threads.to_string());
        }
        #[cfg(windows)]
        {
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            cmd.creation_flags(priority_class(&cfg.priority) | CREATE_NO_WINDOW);
        }
        if self.stopping() {
            return Err(JobErr::Interrupted);
        }
        let mut child = cmd
            .spawn()
            .map_err(|_| JobErr::Failed("the label engine could not be started".into()))?;
        let timeout = cfg.num("timeout_s");
        let rc: Option<i32> = tokio::select! {
            r = child.wait() => r.ok().and_then(|s| s.code()),
            _ = tokio::time::sleep(Duration::from_secs_f64(timeout.max(0.0))) => {
                let _ = child.kill().await; // our own child, by its handle (never by name)
                return Err(JobErr::Failed(format!("the job took longer than {} s and was stopped", timeout as i64)));
            }
            _ = self.stopped() => {
                let _ = child.kill().await;
                return Err(JobErr::Interrupted);
            }
        };
        if self.stopping() {
            return Err(JobErr::Interrupted);
        }
        let w2 = work.clone();
        let res = blocking(move || read_json(&w2.join("result.json"))).await?;
        let Some(res) = res else {
            let w2 = work.clone();
            let svc_work = self.work_dir.clone();
            // the last worker error output is kept in labels_work/last_failure.txt (never logged)
            let _ = blocking(move || Svc::keep_stderr_at(&svc_work, &w2)).await;
            return Err(JobErr::Failed(match rc {
                Some(c) if (0..=255).contains(&c) => {
                    format!("the label engine stopped without a result (exit code {c})")
                }
                _ => "the label engine crashed".into(), // killed by a signal / a Windows exception code
            }));
        };
        if !res
            .get("ok")
            .map(gb_core::settings::truthy)
            .unwrap_or(false)
        {
            let reason = match res.get("reason") {
                Some(v) if gb_core::settings::truthy(v) => match v {
                    Value::String(s) => s.clone(),
                    other => other.to_string(),
                },
                _ => "the label engine reported a failure".into(),
            };
            return Err(JobErr::Failed(util::cut(&reason, 300)));
        }
        Ok((res, work))
    }

    fn keep_stderr_at(work_dir: &Path, work: &Path) {
        if let Ok(data) = std::fs::read(work.join("stderr.txt")) {
            let tail = &data[data.len().saturating_sub(8000)..];
            let _ = std::fs::write(work_dir.join("last_failure.txt"), tail);
        }
    }

    // -------------------------------------------------------------------------------------- read
    async fn do_read(
        self: &Arc<Self>,
        st: &AppState,
        job: &Map<String, Value>,
        cfg: &Cfg,
    ) -> Result<(), JobErr> {
        let bc = s_of(job, "barcode").to_string();
        if !util::is_barcode(&bc) {
            return Err(JobErr::Failed(
                "no label photo for this product any more".into(),
            ));
        }
        let (svc, b2) = (self.clone(), bc.clone());
        let photos = blocking(move || -> std::io::Result<Vec<(String, PathBuf)>> {
            let photos: Vec<(String, PathBuf)> = LABEL_ROLES
                .iter()
                .filter_map(|r| svc.photo(&b2, r).map(|p| (r.to_string(), p)))
                .collect();
            if photos.is_empty() {
                return Ok(photos);
            }
            let mut lab = svc.read_label(&b2).unwrap_or_else(|| new_label(&b2, false));
            lab.insert("state".into(), json!("processing"));
            lab.insert("reason".into(), Value::Null);
            lab.insert("updated_at".into(), json!(iso_at(now_f())));
            lab.entry("version").or_insert(json!(1));
            svc.write_label(&b2, lab)?;
            Ok(photos)
        })
        .await?
        .map_err(|_| JobErr::Failed("the label file could not be written".into()))?;
        if photos.is_empty() {
            return Err(JobErr::Failed(
                "no label photo for this product any more".into(),
            ));
        }
        let t0 = Instant::now();
        let mut ph = Map::new();
        for (r, p) in &photos {
            ph.insert(r.clone(), json!(p.to_string_lossy()));
        }
        let mut spec = Map::new();
        spec.insert("kind".into(), json!("ocr"));
        spec.insert("photos".into(), Value::Object(ph));
        let (res, work) = self.spawn_worker(spec, cfg, s_of(job, "id")).await?;
        let wall = t0.elapsed().as_secs_f64();
        let out = self.finish_read(st, &bc, &photos, res, wall).await;
        let _ = blocking(move || std::fs::remove_dir_all(&work)).await;
        out
    }

    async fn finish_read(
        self: &Arc<Self>,
        st: &AppState,
        bc: &str,
        photos: &[(String, PathBuf)],
        res: Map<String, Value>,
        wall: f64,
    ) -> Result<(), JobErr> {
        let raw = obj(res.get("photos"));
        let roles: Vec<String> = photos.iter().map(|(r, _)| r.clone()).collect();
        let parsed = blocking(move || -> Result<Vec<(String, Value)>, String> {
            let mut per = Vec::new();
            for role in roles {
                let Some(Value::Object(ph)) = raw.get(&role) else {
                    return Err(format!(
                        "the label engine returned nothing for the {role} photo"
                    ));
                };
                let mut p = parse::parse(ph.get("items").unwrap_or(&Value::Null));
                p["seconds"] = ph.get("seconds").cloned().unwrap_or(Value::Null);
                p["size"] = ph.get("size").cloned().unwrap_or(Value::Null);
                per.push((role, p));
            }
            Ok(per)
        })
        .await?
        .map_err(JobErr::Failed)?;
        let stored = stored_values_db(st, bc).await;
        let (svc, bc2) = (self.clone(), bc.to_string());
        blocking(move || -> std::io::Result<()> {
            let merged = parse::merge(&parsed);
            let lab = svc.read_label(&bc2).unwrap_or_else(|| new_label(&bc2, false));
            let prev_user = match lab.get("user_confirmed") {
                Some(Value::Object(u)) => Some(u.clone()),
                _ => None,
            };
            let now = iso_at(now_f());
            let eng = obj(res.get("engine"));
            let pick = |keys: &[&str]| -> Value {
                Value::Object(keys.iter().map(|k| (k.to_string(), eng.get(*k).cloned().unwrap_or(Value::Null))).collect())
            };
            let printed: Vec<String> = merged["printed_barcodes"]
                .as_array()
                .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect())
                .unwrap_or_default();
            let per_secs: Map<String, Value> = parsed.iter().map(|(r, p)| (r.clone(), p["seconds"].clone())).collect();
            let per_map: Map<String, Value> = parsed.iter().map(|(r, p)| (r.clone(), p.clone())).collect();
            let mut new = json!({"version": 1, "barcode": bc2, "state": "ready", "reason": null, "updated_at": now,
                "read_at": now, "parser": parse::PARSER_VERSION,
                "engine": pick(&["name", "version", "model", "runtime", "preprocessing"]),
                "timings": {"model_load_s": res.get("load_s").cloned().unwrap_or(Value::Null),
                            "total_s": pyjson::float_value(parse::py_round(wall, 2)),
                            "photos": per_secs, "peak_mb": res.get("peak_mb").cloned().unwrap_or(Value::Null)},
                "photos": per_map, "merged": merged.clone(),
                "barcode_check": parse::barcode_check(&bc2, &printed)});
            let user = if let Some((source, nutrients)) = stored {
                Some(json!({"source": format!("products_table:{source}"), "nutrients": nutrients}))
            } else {
                prev_user.filter(|u| u.get("nutrients").map(|n| n.is_object()).unwrap_or(false)).map(Value::Object)
            };
            if let Some(user) = user {
                let nutrients = obj(user.get("nutrients"));
                new["result"] = json!("second_opinion");
                new["server_read"] = merged["nutrition"].clone();
                new["comparison"] = parse::compare(&nutrients, &merged["nutrition"]);
                new["user_confirmed"] = user;
            } else {
                new["result"] = json!("primary");
            }
            if let Some(c) = lab.get("cutout") {
                new["cutout"] = c.clone();
            }
            let Value::Object(new) = new else { return Ok(()) };
            svc.write_label(&bc2, new)
        })
        .await?
        .map_err(|_| JobErr::Failed("the label file could not be written".into()))
    }

    // -------------------------------------------------------------------------------------- cut-out
    async fn do_cutout(
        self: &Arc<Self>,
        _st: &AppState,
        job: &Map<String, Value>,
        cfg: &Cfg,
    ) -> Result<(), JobErr> {
        let bc = s_of(job, "barcode").to_string();
        if !util::is_barcode(&bc) {
            return Err(JobErr::Failed(
                "no product photo for this product any more".into(),
            ));
        }
        let (svc, b2) = (self.clone(), bc.clone());
        let photo = blocking(move || -> std::io::Result<Option<PathBuf>> {
            let Some(photo) = svc.photo(&b2, "product") else {
                return Ok(None);
            };
            let mut lab = svc.read_label(&b2).unwrap_or_else(|| new_label(&b2, true));
            let mut c = obj(lab.get("cutout"));
            c.insert("state".into(), json!("processing"));
            c.insert("reason".into(), Value::Null);
            lab.insert("cutout".into(), Value::Object(c));
            lab.insert("updated_at".into(), json!(iso_at(now_f())));
            svc.write_label(&b2, lab)?;
            Ok(Some(photo))
        })
        .await?
        .map_err(|_| JobErr::Failed("the label file could not be written".into()))?;
        let Some(photo) = photo else {
            return Err(JobErr::Failed(
                "no product photo for this product any more".into(),
            ));
        };
        let t0 = Instant::now();
        let mut spec = Map::new();
        spec.insert("kind".into(), json!("cutout"));
        spec.insert("photo".into(), json!(photo.to_string_lossy()));
        let (res, work) = self.spawn_worker(spec, cfg, s_of(job, "id")).await?;
        let (svc, w2) = (self.clone(), work.clone());
        let out = blocking(move || -> Result<(), String> {
            let mut outs = Vec::new();
            for name in ["cutout.webp", "clean.webp"] {
                let p = w2.join(name);
                let ok = std::fs::metadata(&p).map(|m| m.is_file() && m.len() <= WEBP_MAX).unwrap_or(false)
                    && read_head(&p).map(|h| is_webp(&h)).unwrap_or(false);
                if !ok {
                    return Err(format!("the label engine did not produce a valid {name}"));
                }
                outs.push((name, p));
            }
            let dest = svc.products.join(&bc);
            if !dest.is_dir() {
                return Err("the product was deleted while the job ran".into());
            }
            for (name, p) in outs {
                // atomic: a reader sees the old file or the new one
                std::fs::rename(&p, dest.join(name)).map_err(|_| "the cut-out could not be stored".to_string())?;
            }
            let mut lab = svc.read_label(&bc).unwrap_or_else(|| new_label(&bc, true));
            let eng = obj(res.get("engine"));
            let g = |k: &str| res.get(k).cloned().unwrap_or(Value::Null);
            let engine: Map<String, Value> =
                ["name", "version", "model", "composite"].iter().map(|k| (k.to_string(), eng.get(*k).cloned().unwrap_or(Value::Null))).collect();
            lab.insert(
                "cutout".into(),
                json!({"state": "ready", "reason": null, "at": iso_at(now_f()), "engine": engine,
                       "timings": {"model_load_s": g("load_s"), "mask_s": g("seconds"),
                                   "total_s": pyjson::float_value(parse::py_round(t0.elapsed().as_secs_f64(), 2)),
                                   "peak_mb": g("peak_mb")},
                       "files": ["cutout.webp", "clean.webp"]}),
            );
            lab.insert("updated_at".into(), json!(iso_at(now_f())));
            lab.entry("state").or_insert(json!("none"));
            svc.write_label(&bc, lab).map_err(|_| "the label file could not be written".to_string())
        })
        .await?
        .map_err(JobErr::Failed);
        let _ = blocking(move || std::fs::remove_dir_all(&work)).await;
        out
    }
}

fn read_head(p: &Path) -> std::io::Result<Vec<u8>> {
    use std::io::Read;
    let mut f = std::fs::File::open(p)?;
    let mut b = vec![0u8; 16];
    let mut n = 0;
    while n < 16 {
        let k = f.read(&mut b[n..])?;
        if k == 0 {
            break;
        }
        n += k;
    }
    b.truncate(n);
    Ok(b)
}

/// Nutrition the products table already holds: (source, {kcal, protein, ...}) or None (Python `stored_values_db`).
async fn stored_values_db(st: &AppState, barcode: &str) -> Option<(String, Map<String, Value>)> {
    let bc = barcode.to_string();
    st.db
        .read(move |c| {
            let mut stmt = c.prepare_cached("SELECT * FROM products WHERE barcode=?")?;
            let r = stmt
                .query_row(params![bc], |row| {
                    let mut nut = Map::new();
                    for (k, _) in parse::DB_TO_LABEL {
                        nut.insert(k.to_string(), row.v(&format!("{k}_100g"))?);
                    }
                    let src = row.v("source")?;
                    Ok((src, nut))
                })
                .optional()?;
            Ok(r)
        })
        .await
        .ok()
        .flatten()
        .and_then(|(src, nut)| {
            if nut.values().all(|v| v.is_null()) {
                return None;
            }
            let source = match src {
                Value::String(s) if !s.is_empty() => s,
                Value::Null => "user".to_string(),
                Value::String(_) => "user".to_string(),
                other => other.to_string(),
            };
            Some((source, nut))
        })
}
