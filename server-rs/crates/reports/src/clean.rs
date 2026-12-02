//! Pure parts of reports.py: `clean_report`, `clean_correction`, `canon`, `same`, `confusions`, `compute_accuracy`.
use crate::redact::{self, cut, py_strip, redact_val, short, Allowed, Secrets};
use gb_core::time::{iso, parse_ts, Ts};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::OnceLock;

pub const REPORT_MAX_BYTES: usize = 32 * 1024;
pub const CORRECTION_MAX_BYTES: usize = 64 * 1024;
pub const KINDS: [&str; 3] = ["error", "crash", "manual"];
pub const CRUMBS_MAX: usize = 30;
pub const CRUMB_NAME_MAX: usize = 80;

fn re(p: &str) -> regex::Regex {
    regex::Regex::new(p).expect("regex")
}

struct Res {
    client_id: regex::Regex,
    field: regex::Regex,
    role: regex::Regex,
    clean_s: regex::Regex,
    ws: regex::Regex,
    numunit: regex::Regex,
}

fn res() -> &'static Res {
    static R: OnceLock<Res> = OnceLock::new();
    R.get_or_init(|| Res {
        // Python `re.match(...$)`: `$` also matches before ONE trailing newline
        client_id: re(r"^[A-Za-z0-9._:-]{1,64}\n?\z"),
        field: re(r"^[a-z0-9_]{1,40}\n?\z"),
        role: re(r"^[a-z0-9_]{1,24}\n?\z"),
        clean_s: re(r"[^\p{L}\p{N}_.+\- ]"),
        ws: re(r"[\s\x1c-\x1f]+"),
        numunit: re(r"^[\s\x1c-\x1f]*([0-9]+(?:[.,][0-9]+)?|[.,][0-9]+)[\s\x1c-\x1f]*([a-zA-Zµ%]+)?[\s\x1c-\x1f]*\n?\z"),
    })
}

/// `_size(item)`: compact JSON length in UTF-8 bytes.
pub fn size(v: &Value) -> usize {
    serde_json::to_string(v).map(|s| s.len()).unwrap_or(1 << 30)
}

/// `_parse(s)`: lenient ISO timestamp (<= 40 chars) -> UTC.
pub fn parse_time(v: Option<&Value>) -> Option<Ts> {
    let Some(Value::String(s)) = v else {
        return None;
    };
    if py_strip(s).is_empty() || s.chars().count() > 40 {
        return None;
    }
    parse_ts(py_strip(s))
}

/// `_int(x, lo, hi)`.
pub fn py_int(x: Option<&Value>, lo: i64, hi: i64) -> Option<i64> {
    let Some(Value::Number(n)) = x else {
        return None;
    };
    let v = if let Some(i) = n.as_i64() {
        i
    } else if n.as_u64().is_some() {
        return None;
    } else {
        let f = n.as_f64()?;
        if !f.is_finite() || f.abs() >= 9.2e18 {
            return None;
        }
        f.trunc() as i64
    };
    (lo..=hi).contains(&v).then_some(v)
}

fn occurred(v: Option<&Value>, now: &Ts) -> String {
    match parse_time(v) {
        Some(d) if d <= *now + chrono::Duration::days(1) => iso(&d),
        _ => iso(now),
    }
}

/// One clean, redacted problem report (`clean_report` result; `breadcrumbs` already JSON text).
#[derive(Clone, Debug, PartialEq)]
pub struct CleanReport {
    pub client_id: String,
    pub fingerprint: String,
    pub kind: String,
    pub app_version: String,
    pub build: Option<i64>,
    pub android: String,
    pub device_model: String,
    pub screen: String,
    pub error_type: String,
    pub message: String,
    pub stack: String,
    pub breadcrumbs: String,
    pub free_mb: Option<i64>,
    pub total_mb: Option<i64>,
    pub occurred_at: String,
}

impl CleanReport {
    pub fn to_json(&self) -> Value {
        json!({"client_id": self.client_id, "fingerprint": self.fingerprint, "kind": self.kind,
               "app_version": self.app_version, "build": self.build, "android": self.android,
               "device_model": self.device_model, "screen": self.screen, "error_type": self.error_type,
               "message": self.message, "stack": self.stack, "breadcrumbs": self.breadcrumbs,
               "free_mb": self.free_mb, "total_mb": self.total_mb, "occurred_at": self.occurred_at})
    }
}

/// `clean_report(it, now)`: one wire report -> a clean, redacted row, or None (rejected).
pub fn clean_report(it: &Value, now: &Ts, sec: &Secrets) -> Option<CleanReport> {
    let o = it.as_object()?;
    if size(it) > REPORT_MAX_BYTES {
        return None;
    }
    let cid = match o.get("client_id") {
        Some(Value::String(s)) if res().client_id.is_match(py_strip(s)) => py_strip(s).to_string(),
        _ => return None,
    };
    let kind = match o.get("kind") {
        Some(Value::String(k)) if KINDS.contains(&k.as_str()) => k.clone(),
        _ => return None,
    };
    let error_type = short(o.get("error_type"), 80, Allowed::ErrorType, sec);
    let screen = short(o.get("screen"), 80, Allowed::Screen, sec);
    let mut fp = redact_val(o.get("fingerprint"), redact::FP_MAX, false, sec);
    if fp.is_empty() {
        fp = redact::redact(
            &format!("{error_type}|{screen}"),
            redact::FP_MAX,
            false,
            sec,
        );
    }
    if fp.is_empty() {
        fp = kind.clone();
    }
    let mut crumbs = Vec::new();
    if let Some(Value::Array(raw)) = o.get("breadcrumbs") {
        let start = raw.len().saturating_sub(CRUMBS_MAX);
        for b in &raw[start..] {
            let Some(bo) = b.as_object() else { continue };
            let t = parse_time(bo.get("t")).map(|d| iso(&d));
            let mut k = short(bo.get("kind"), 24, Allowed::CrumbKind, sec).to_lowercase();
            if k.is_empty() {
                k = "other".into();
            }
            let name = short(bo.get("name"), CRUMB_NAME_MAX, Allowed::CrumbName, sec);
            crumbs.push(json!({"t": t, "kind": k, "name": name}));
        }
    }
    let empty = Map::new();
    let mem = o
        .get("memory")
        .and_then(|m| m.as_object())
        .unwrap_or(&empty);
    Some(CleanReport {
        client_id: cid,
        fingerprint: fp,
        kind,
        app_version: short(o.get("app_version"), 24, Allowed::AppVersion, sec),
        build: py_int(o.get("build"), 0, 1_000_000_000),
        android: short(o.get("android"), 24, Allowed::Android, sec),
        device_model: short(o.get("device_model"), 48, Allowed::DeviceModel, sec),
        screen,
        error_type,
        message: redact_val(o.get("message"), redact::MSG_MAX, true, sec),
        stack: redact_val(o.get("stack"), redact::STACK_MAX, true, sec),
        breadcrumbs: gb_core::pyjson::dumps_utf8(&Value::Array(crumbs)),
        free_mb: py_int(mem.get("free_mb"), 0, 10_000_000),
        total_mb: py_int(mem.get("total_mb"), 0, 10_000_000),
        occurred_at: occurred(o.get("occurred_at"), now),
    })
}

// ---------------------------------------------------------------------------------------------- label corrections
/// `_val(v)`: number | string | null.
fn val(v: &Value) -> Value {
    match v {
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                if i.unsigned_abs() < 1_000_000_000 {
                    return v.clone();
                }
                return Value::Null;
            }
            match n.as_f64() {
                Some(f) if f.is_finite() && f.abs() < 1e9 => v.clone(),
                _ => Value::Null,
            }
        }
        Value::String(s) => {
            let c = redact::ctrl_to_space(s);
            let t = cut(py_strip(&c), 120);
            if t.is_empty() {
                Value::Null
            } else {
                Value::String(t.to_string())
            }
        }
        _ => Value::Null,
    }
}

/// `_fields(d)`: None -> {}; not an object or > 80 keys -> rejected.
fn fields(d: Option<&Value>) -> Option<Map<String, Value>> {
    match d {
        None | Some(Value::Null) => Some(Map::new()),
        Some(Value::Object(m)) if m.len() <= 80 => Some(
            m.iter()
                .filter(|(k, _)| res().field.is_match(k))
                .map(|(k, v)| (k.clone(), val(v)))
                .collect(),
        ),
        _ => None,
    }
}

#[derive(Clone, Debug)]
pub struct CleanCorrection {
    pub client_id: String,
    pub barcode: String,
    pub app_version: String,
    pub engine: String,
    pub photos: Value,
    pub parsed: Value,
    pub confirmed: Value,
    pub corrected: Value,
    pub occurred_at: String,
}

impl CleanCorrection {
    pub fn to_json(&self) -> Value {
        json!({"client_id": self.client_id, "barcode": self.barcode, "app_version": self.app_version,
               "engine": self.engine, "photos": self.photos, "parsed": self.parsed, "confirmed": self.confirmed,
               "corrected": self.corrected, "occurred_at": self.occurred_at})
    }
}

fn clean_s(x: Option<&Value>, n: usize) -> String {
    match x {
        Some(Value::String(s)) => cut(&res().clean_s.replace_all(py_strip(s), "_"), n).to_string(),
        _ => String::new(),
    }
}

/// `clean_correction(it, now)`.
pub fn clean_correction(it: &Value, now: &Ts) -> Option<CleanCorrection> {
    let o = it.as_object()?;
    if size(it) > CORRECTION_MAX_BYTES {
        return None;
    }
    let cid = match o.get("client_id") {
        Some(Value::String(s)) if res().client_id.is_match(py_strip(s)) => py_strip(s).to_string(),
        _ => return None,
    };
    let barcode = match o.get("barcode") {
        Some(Value::String(b)) if gb_core::util::is_barcode(b) => b.clone(),
        _ => return None,
    };
    let parsed = fields(o.get("parsed"))?;
    let confirmed = fields(o.get("confirmed"))?;
    let mut corrected: Vec<String> = match o.get("corrected") {
        Some(Value::Array(a)) => a
            .iter()
            .filter_map(|f| f.as_str())
            .filter(|f| res().field.is_match(f))
            .map(str::to_string)
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect(),
        _ => vec![],
    };
    corrected.truncate(80);
    let mut photos = Vec::new();
    if let Some(Value::Array(ps)) = o.get("photos") {
        for p in ps.iter().take(6) {
            let Some(po) = p.as_object() else { continue };
            let role = match po.get("role") {
                Some(Value::String(r)) if res().role.is_match(r) => r.clone(),
                _ => "unknown".to_string(),
            };
            let mut lines = Vec::new();
            if let Some(Value::Array(ls)) = po.get("lines") {
                for ln in ls.iter().take(400) {
                    let Some(lo) = ln.as_object() else { continue };
                    let Some(Value::String(text)) = lo.get("text") else {
                        continue;
                    };
                    let cf = match lo.get("conf") {
                        Some(Value::Number(n)) => n
                            .as_f64()
                            .filter(|f| f.is_finite() && (0.0..=1.0).contains(f)),
                        _ => None,
                    };
                    let t = cut(&redact::ctrl_to_space(text), 300).to_string();
                    lines.push(json!({"text": t, "conf": cf.map(gb_core::pyjson::float_value)}));
                }
            }
            photos.push(json!({"role": role, "lines": lines}));
        }
    }
    Some(CleanCorrection {
        client_id: cid,
        barcode,
        app_version: clean_s(o.get("app_version"), 24),
        engine: clean_s(o.get("engine"), 40),
        photos: Value::Array(photos),
        parsed: Value::Object(parsed),
        confirmed: Value::Object(confirmed),
        corrected: json!(corrected),
        occurred_at: occurred(o.get("occurred_at"), now),
    })
}

// ---------------------------------------------------------------------------------------------- accuracy
fn num(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        _ => None,
    }
}

/// `canon(v)`.
pub fn canon(v: &Value) -> String {
    match v {
        Value::Null | Value::Bool(_) => String::new(),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                return i.to_string();
            }
            if let Some(u) = n.as_u64() {
                return u.to_string();
            }
            let f = n.as_f64().unwrap_or(0.0);
            if f == f.trunc() {
                format!("{f:.0}")
            } else {
                let s = format!("{f:.6}");
                s.trim_end_matches('0').trim_end_matches('.').to_string()
            }
        }
        Value::String(s) => res().ws.replace_all(py_strip(s), " ").into_owned(),
        other => res()
            .ws
            .replace_all(py_strip(&py_str(other)), " ")
            .into_owned(),
    }
}

/// `str(v)` for lists / dicts (never produced by the server's own cleaning; best effort).
fn py_str(v: &Value) -> String {
    v.to_string()
}

/// `same(a, b)`.
pub fn same(a: &Value, b: &Value) -> bool {
    if let (Some(x), Some(y)) = (num(a), num(b)) {
        return (x - y).abs() <= 1e-9 * 1f64.max(x.abs()).max(y.abs());
    }
    canon(a).to_lowercase() == canon(b).to_lowercase()
}

fn pair(x: &str, y: &str) -> String {
    if x <= y {
        format!("{x}<->{y}")
    } else {
        format!("{y}<->{x}")
    }
}

/// `confusions(read, truth)`.
pub fn confusions(read: &Value, truth: &Value) -> Vec<String> {
    let mut sa = canon(read);
    let mut sb = canon(truth);
    let mut out = Vec::new();
    let r = &res().numunit;
    if let (Some(ma), Some(mb)) = (r.captures(&sa), r.captures(&sb)) {
        let ua = ma
            .get(2)
            .map(|m| m.as_str().to_lowercase())
            .unwrap_or_default();
        let ub = mb
            .get(2)
            .map(|m| m.as_str().to_lowercase())
            .unwrap_or_default();
        if ua != ub && !ua.is_empty() && !ub.is_empty() {
            out.push(pair(&ua, &ub));
        }
        let na = ma[1].replace(',', ".");
        let nb = mb[1].replace(',', ".");
        sa = na;
        sb = nb;
        if let (Ok(x), Ok(y)) = (sa.parse::<f64>(), sb.parse::<f64>()) {
            if x == y {
                return out;
            }
        }
    }
    if sa == sb {
        return out;
    }
    let da = sa.replace('.', "");
    let db = sb.replace('.', "");
    if da.trim_start_matches('0') == db.trim_start_matches('0') && !da.is_empty() {
        out.push("decimal point".into());
        return out;
    }
    let ca: Vec<char> = sa.chars().collect();
    let cb: Vec<char> = sb.chars().collect();
    if ca.len() == cb.len() {
        for (x, y) in ca.iter().zip(cb.iter()) {
            if x != y {
                out.push(pair(&x.to_string(), &y.to_string()));
            }
        }
    } else if ca.len().abs_diff(cb.len()) == 1 {
        out.push("digit missing/extra".into());
    } else {
        out.push("other".into());
    }
    out
}

/// Python `round(100.0 * n / d, 1)` (None when d == 0).
pub fn pct(n: i64, d: i64) -> Value {
    if d == 0 {
        return Value::Null;
    }
    let x = 100.0 * n as f64 / d as f64;
    gb_core::pyjson::float_value(py_round1(x))
}

/// Python `round(x, 1)`: correctly rounded, ties to even on the exact binary value.
pub fn py_round1(x: f64) -> f64 {
    // Rust's `{:.1}` formats the exact binary value with round-half-even on exact ties, like Python's dtoa.
    format!("{x:.1}").parse().unwrap_or(x)
}

/// Python Counter with `most_common` (count desc, ties in first-seen order).
#[derive(Default)]
pub struct Counter {
    order: Vec<String>,
    counts: HashMap<String, i64>,
}

impl Counter {
    pub fn add(&mut self, k: &str) {
        match self.counts.get_mut(k) {
            Some(c) => *c += 1,
            None => {
                self.order.push(k.to_string());
                self.counts.insert(k.to_string(), 1);
            }
        }
    }
    pub fn most_common(&self, n: usize) -> Vec<(String, i64)> {
        let mut v: Vec<(String, i64)> = self
            .order
            .iter()
            .map(|k| (k.clone(), self.counts[k]))
            .collect();
        v.sort_by_key(|a| std::cmp::Reverse(a.1)); // stable: ties keep first-seen order
        v.truncate(n);
        v
    }
}

#[derive(Default, Clone, Copy)]
struct Tally {
    right: i64,
    corrected: i64,
    empty: i64,
}

impl Tally {
    fn add(&mut self, v: &str) {
        match v {
            "right" => self.right += 1,
            "corrected" => self.corrected += 1,
            _ => self.empty += 1,
        }
    }
    fn row(&self) -> Map<String, Value> {
        let t = self.right + self.corrected + self.empty;
        let mut m = Map::new();
        m.insert("right".into(), json!(self.right));
        m.insert("corrected".into(), json!(self.corrected));
        m.insert("empty".into(), json!(self.empty));
        m.insert("total".into(), json!(t));
        m.insert("right_pct".into(), pct(self.right, t));
        m
    }
}

struct Label {
    barcode: String,
    records: i64,
    tally: Tally,
    wrong_fields: Counter,
}

fn obj_or_empty(v: Option<&Value>) -> Map<String, Value> {
    match v {
        Some(Value::Object(m)) => m.clone(),
        _ => Map::new(),
    }
}

fn truthy_str(v: Option<&Value>) -> Option<&str> {
    match v {
        Some(Value::String(s)) if !s.is_empty() => Some(s),
        _ => None,
    }
}

/// `compute_accuracy(records, top=15)`.
pub fn compute_accuracy(records: &[Value], top: usize) -> Value {
    let mut fields: BTreeMap<String, Tally> = BTreeMap::new();
    let mut months: BTreeMap<String, Tally> = BTreeMap::new();
    let mut conf = Counter::default();
    let mut labels: Vec<Label> = Vec::new();
    let mut label_ix: HashMap<String, usize> = HashMap::new();
    let mut n = 0i64;
    for r in records {
        n += 1;
        let p = obj_or_empty(r.get("parsed"));
        let cf = obj_or_empty(r.get("confirmed"));
        let corr: BTreeSet<String> = match r.get("corrected") {
            Some(Value::Array(a)) => a
                .iter()
                .filter_map(|x| x.as_str().map(str::to_string))
                .collect(),
            _ => BTreeSet::new(),
        };
        let bc = truthy_str(r.get("barcode")).unwrap_or("?").to_string();
        let li = *label_ix.entry(bc.clone()).or_insert_with(|| {
            labels.push(Label {
                barcode: bc.clone(),
                records: 0,
                tally: Tally::default(),
                wrong_fields: Counter::default(),
            });
            labels.len() - 1
        });
        labels[li].records += 1;
        let occ = truthy_str(r.get("occurred_at")).unwrap_or("");
        let mk = cut(occ, 7);
        let mk = if mk.is_empty() {
            "unknown".to_string()
        } else {
            mk.to_string()
        };
        let mon = months.entry(mk).or_default();
        let mut keys: BTreeSet<String> = p.keys().cloned().collect();
        keys.extend(cf.keys().cloned());
        keys.extend(corr.iter().cloned());
        for f in &keys {
            let pv = p.get(f).filter(|v| !v.is_null());
            let cv = cf.get(f).filter(|v| !v.is_null());
            let v = match (pv, cv) {
                (None, None) => continue,
                (None, _) => "empty",
                (Some(pv), cv) => {
                    if corr.contains(f) || cv.is_none() || !same(pv, cv.unwrap_or(&Value::Null)) {
                        if let Some(cv) = cv {
                            for c in confusions(pv, cv) {
                                conf.add(&c);
                            }
                        }
                        "corrected"
                    } else {
                        "right"
                    }
                }
            };
            fields.entry(f.clone()).or_default().add(v);
            mon.add(v);
            labels[li].tally.add(v);
            if v != "right" {
                labels[li].wrong_fields.add(f);
            }
        }
    }
    let mut per_field: Vec<(String, Tally)> = fields.iter().map(|(k, t)| (k.clone(), *t)).collect();
    per_field.sort_by(|a, b| {
        let ta = a.1.right + a.1.corrected + a.1.empty;
        let tb = b.1.right + b.1.corrected + b.1.empty;
        tb.cmp(&ta).then_with(|| a.0.cmp(&b.0))
    });
    let per_field: Vec<Value> = per_field
        .iter()
        .map(|(f, t)| {
            let mut m = Map::new();
            m.insert("field".into(), json!(f));
            m.extend(t.row());
            Value::Object(m)
        })
        .collect();
    let mut overall = Tally::default();
    for t in fields.values() {
        overall.right += t.right;
        overall.corrected += t.corrected;
        overall.empty += t.empty;
    }
    struct Worst {
        v: Value,
        pct: f64,
        wrong: i64,
        barcode: String,
    }
    let mut worst: Vec<Worst> = Vec::new();
    for lab in &labels {
        let t = lab.tally.right + lab.tally.corrected + lab.tally.empty;
        let wrong = lab.tally.corrected + lab.tally.empty;
        if wrong > 0 {
            let wp = pct(wrong, t);
            let wf: Vec<String> = lab
                .wrong_fields
                .most_common(8)
                .into_iter()
                .map(|(f, _)| f)
                .collect();
            worst.push(Worst {
                pct: wp.as_f64().unwrap_or(0.0),
                wrong,
                barcode: lab.barcode.clone(),
                v: json!({"barcode": lab.barcode, "records": lab.records, "fields": t, "right": lab.tally.right,
                          "corrected": lab.tally.corrected, "empty": lab.tally.empty, "wrong_pct": wp,
                          "wrong_fields": wf}),
            });
        }
    }
    worst.sort_by(|a, b| {
        b.pct
            .partial_cmp(&a.pct)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(b.wrong.cmp(&a.wrong))
            .then_with(|| a.barcode.cmp(&b.barcode))
    });
    let by_month: Vec<Value> = months
        .iter()
        .map(|(k, t)| {
            let mut m = Map::new();
            m.insert("month".into(), json!(k));
            m.extend(t.row());
            Value::Object(m)
        })
        .collect();
    let confs: Vec<Value> = conf
        .most_common(top)
        .into_iter()
        .map(|(k, v)| json!({"pair": k, "count": v}))
        .collect();
    json!({"records": n, "labels": labels.len(), "overall": Value::Object(overall.row()), "fields": per_field,
           "by_month": by_month, "confusions": confs,
           "worst_labels": worst.into_iter().take(10).map(|w| w.v).collect::<Vec<_>>()})
}
