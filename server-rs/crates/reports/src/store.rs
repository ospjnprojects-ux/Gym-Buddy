//! SQL parts of reports.py: ingest, prune, group list, detail, ack, export, label-correction summary + accuracy.
use crate::clean::{self, CleanCorrection, CleanReport, Counter};
use gb_core::prelude::*;
use gb_core::time::{iso, Ts};
use rusqlite::Connection;
use std::cmp::Ordering;

pub const RETENTION_DAYS: i64 = 90;
pub const REPORT_ROWS_CAP: i64 = 50_000;
pub const CORR_ROWS_CAP: i64 = 100_000;
pub const DETAIL_OCCURRENCES: usize = 20;

pub fn cutoff(now: &Ts) -> String {
    iso(&(*now - chrono::Duration::days(RETENTION_DAYS)))
}

/// `group_id(fingerprint)`.
pub fn group_id(fp: &str) -> String {
    util::sha256_hex(format!("gymbuddy-diag:{fp}"))[..12].to_string()
}

fn counts(acc: i64, dup: i64, rej: i64) -> Value {
    json!({"accepted": acc, "duplicates": dup, "rejected": rej})
}

/// `ingest_reports` (inside the caller's write transaction). `items` are already cleaned (None = rejected).
pub fn ingest_reports(
    c: &Connection,
    device_id: &str,
    items: &[Option<CleanReport>],
    now: &Ts,
) -> ApiResult<Value> {
    let rec = iso(now);
    let (mut acc, mut dup, mut rej) = (0, 0, 0);
    for it in items {
        let Some(r) = it else {
            rej += 1;
            continue;
        };
        // the phone's client id is only an idempotency key: stored as a one-way hash, never as sent
        let cid = util::sha256_hex(format!("gymbuddy-diag-cid:{}", r.client_id))[..32].to_string();
        let n = c
            .prepare_cached(
                "INSERT OR IGNORE INTO diag_reports(device_id,client_id,fingerprint,kind,app_version,build,android,\
                 device_model,screen,error_type,message,stack,breadcrumbs,free_mb,total_mb,occurred_at,received_at) \
                 VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            )?
            .execute(params![
                device_id,
                cid,
                r.fingerprint,
                r.kind,
                r.app_version,
                r.build,
                r.android,
                r.device_model,
                r.screen,
                r.error_type,
                r.message,
                r.stack,
                r.breadcrumbs,
                r.free_mb,
                r.total_mb,
                r.occurred_at,
                rec
            ])?;
        if n != 1 {
            dup += 1;
            continue;
        }
        acc += 1;
        c.prepare_cached(
            "INSERT OR IGNORE INTO diag_groups(id, fingerprint, created_at) VALUES(?,?,?)",
        )?
        .execute(params![group_id(&r.fingerprint), r.fingerprint, rec])?;
    }
    prune(c, now)?;
    Ok(counts(acc, dup, rej))
}

/// Retention: reports older than RETENTION_DAYS (received) go, then groups without reports; hard row cap.
pub fn prune(c: &Connection, now: &Ts) -> ApiResult<usize> {
    let mut n = c.execute(
        "DELETE FROM diag_reports WHERE received_at < ?",
        params![cutoff(now)],
    )?;
    let total: i64 = c.query_row("SELECT COUNT(*) FROM diag_reports", [], |r| r.get(0))?;
    if total > REPORT_ROWS_CAP {
        n += c.execute(
            "DELETE FROM diag_reports WHERE id IN (SELECT id FROM diag_reports ORDER BY id LIMIT ?)",
            params![total - REPORT_ROWS_CAP],
        )?;
    }
    if n > 0 {
        c.execute("DELETE FROM diag_groups WHERE fingerprint NOT IN (SELECT DISTINCT fingerprint FROM diag_reports)", [])?;
    }
    Ok(n)
}

// ------------------------------------------------------------------------------------------------ read
#[derive(PartialEq, Eq, PartialOrd, Ord, Debug)]
enum VPart {
    S(String),
    N(String), // digits without leading zeros (compared by length, then text)
}

fn num_key(d: &str) -> String {
    let t = d.trim_start_matches('0');
    t.to_string()
}

/// `_vkey(v)`: natural sort key (`re.split(r"(\d+)")`, digit runs compared as integers).
fn vkey(v: &str) -> Vec<VPart> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut digits = false;
    for ch in v.chars() {
        let d = ch.is_ascii_digit();
        if d != digits {
            out.push(if digits {
                VPart::N(num_key(&cur))
            } else {
                VPart::S(std::mem::take(&mut cur))
            });
            cur.clear();
            digits = d;
        }
        cur.push(ch);
    }
    out.push(if digits {
        VPart::N(num_key(&cur))
    } else {
        VPart::S(cur)
    });
    if digits {
        out.push(VPart::S(String::new())); // re.split ends with the (empty) text after the last number
    }
    out
}

fn cmp_vkey(a: &[VPart], b: &[VPart]) -> Ordering {
    for (x, y) in a.iter().zip(b.iter()) {
        let o = match (x, y) {
            (VPart::N(p), VPart::N(q)) => p.len().cmp(&q.len()).then_with(|| p.cmp(q)),
            (VPart::S(p), VPart::S(q)) => p.cmp(q),
            (p, q) => p.cmp(q),
        };
        if o != Ordering::Equal {
            return o;
        }
    }
    a.len().cmp(&b.len())
}

/// Sort app versions like Python `sorted(..., key=_vkey)`.
pub fn sort_versions(v: &mut [String]) {
    v.sort_by(|a, b| cmp_vkey(&vkey(a), &vkey(b)));
}

/// `_group_rows(c, now)`: one entry per fingerprint, newest last_seen first.
pub fn group_rows(c: &Connection, now: &Ts) -> ApiResult<Vec<Map<String, Value>>> {
    let mut st = c.prepare_cached(
        "SELECT fingerprint, COUNT(*) AS n, MIN(occurred_at) AS first_seen, MAX(occurred_at) AS last_seen, \
         MAX(received_at) AS last_received, MAX(id) AS last_id, COUNT(DISTINCT device_id) AS devices, \
         GROUP_CONCAT(DISTINCT app_version) AS versions FROM diag_reports WHERE received_at >= ? \
         GROUP BY fingerprint",
    )?;
    struct G {
        fp: String,
        n: i64,
        first: Option<String>,
        last: Option<String>,
        last_received: Option<String>,
        last_id: i64,
        devices: i64,
        versions: Option<String>,
    }
    let gs: Vec<G> = st
        .query_map(params![cutoff(now)], |r| {
            Ok(G {
                fp: r.get("fingerprint")?,
                n: r.get("n")?,
                first: r.get("first_seen")?,
                last: r.get("last_seen")?,
                last_received: r.get("last_received")?,
                last_id: r.get("last_id")?,
                devices: r.get("devices")?,
                versions: r.get("versions")?,
            })
        })?
        .collect::<Result<_, _>>()?;
    let mut out = Vec::with_capacity(gs.len());
    for g in gs {
        let last = c
            .prepare_cached(
                "SELECT kind, error_type, message, screen FROM diag_reports WHERE id=?",
            )?
            .query_row(params![g.last_id], |r| {
                Ok((
                    r.get::<_, String>("kind")?,
                    r.get::<_, String>("error_type")?,
                    r.get::<_, String>("message")?,
                    r.get::<_, String>("screen")?,
                ))
            })?;
        let grp = c
            .prepare_cached("SELECT id, acked_at FROM diag_groups WHERE fingerprint=?")?
            .query_row(params![g.fp], |r| {
                Ok((
                    r.get::<_, String>("id")?,
                    r.get::<_, Option<String>>("acked_at")?,
                ))
            })
            .optional()?;
        let (gid, acked_at) = match grp {
            Some((id, a)) => (id, a),
            None => (group_id(&g.fp), None),
        };
        let mut versions: Vec<String> = Vec::new();
        for v in g.versions.as_deref().unwrap_or("").split(',') {
            if !v.is_empty() && !versions.iter().any(|x| x == v) {
                versions.push(v.to_string());
            }
        }
        sort_versions(&mut versions);
        let lr = g.last_received.clone().unwrap_or_default();
        let acked = matches!(&acked_at, Some(a) if !a.is_empty() && a.as_str() >= lr.as_str());
        let v = json!({"id": gid, "fingerprint": g.fp, "kind": last.0, "error_type": last.1, "message": last.2,
                       "screen": last.3, "first_seen": g.first, "last_seen": g.last,
                       "last_received": g.last_received, "count": g.n, "devices": g.devices,
                       "app_versions": versions, "acked": acked, "acked_at": acked_at});
        if let Value::Object(m) = v {
            out.push(m);
        }
    }
    let key = |m: &Map<String, Value>, k: &str| {
        m.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string()
    };
    out.sort_by(|a, b| {
        let ka = (key(a, "last_seen"), key(a, "last_received"));
        let kb = (key(b, "last_seen"), key(b, "last_received"));
        kb.cmp(&ka)
    });
    Ok(out)
}

fn is_acked(g: &Map<String, Value>) -> bool {
    g.get("acked").and_then(|v| v.as_bool()).unwrap_or(false)
}

/// `{reports, unacked, total, retention_days}`.
pub fn list_view(c: &Connection, now: &Ts) -> ApiResult<Value> {
    let g = group_rows(c, now)?;
    let unacked = g.iter().filter(|r| !is_acked(r)).count();
    let total = g.len();
    Ok(json!({"reports": g, "unacked": unacked, "total": total, "retention_days": RETENTION_DAYS}))
}

/// `_find_group`: exact id or unique prefix (>= 6 hex).
fn find_group(c: &Connection, rid: &str, now: &Ts) -> ApiResult<Option<Map<String, Value>>> {
    let rid = crate::redact::py_strip(rid).to_lowercase();
    let ok = (4..=12).contains(&rid.len())
        && rid.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    if !ok {
        return Ok(None);
    }
    let gid = |g: &Map<String, Value>| {
        g.get("id")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string()
    };
    let hits: Vec<Map<String, Value>> = group_rows(c, now)?
        .into_iter()
        .filter(|g| {
            let id = gid(g);
            id == rid || (rid.len() >= 6 && id.starts_with(&rid))
        })
        .collect();
    let exact: Vec<&Map<String, Value>> = hits.iter().filter(|g| gid(g) == rid).collect();
    if !exact.is_empty() {
        return Ok(if exact.len() == 1 {
            Some(exact[0].clone())
        } else {
            None
        });
    }
    Ok(if hits.len() == 1 {
        hits.into_iter().next()
    } else {
        None
    })
}

fn most_common(vals: &[String]) -> Value {
    let mut c = Counter::default();
    for v in vals {
        c.add(if v.is_empty() { "-" } else { v });
    }
    Value::Array(
        c.most_common(10)
            .into_iter()
            .map(|(k, n)| json!({"value": k, "count": n}))
            .collect(),
    )
}

/// `detail(c, rid)`: one group with the latest stack + breadcrumbs, the last occurrences and where it happens.
pub fn detail(c: &Connection, rid: &str, now: &Ts) -> ApiResult<Option<Value>> {
    let Some(mut g) = find_group(c, rid, now)? else {
        return Ok(None);
    };
    let fp = g
        .get("fingerprint")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    struct Row {
        occurred_at: String,
        received_at: String,
        kind: String,
        app_version: String,
        build: Option<i64>,
        android: String,
        device_model: String,
        screen: String,
        stack: String,
        breadcrumbs: Option<String>,
        free_mb: Option<i64>,
        total_mb: Option<i64>,
    }
    let rows: Vec<Row> = c
        .prepare_cached(
            "SELECT * FROM diag_reports WHERE fingerprint=? AND received_at >= ? ORDER BY id DESC",
        )?
        .query_map(params![fp, cutoff(now)], |r| {
            Ok(Row {
                occurred_at: r.get("occurred_at")?,
                received_at: r.get("received_at")?,
                kind: r.get("kind")?,
                app_version: r.get("app_version")?,
                build: r.get("build")?,
                android: r.get("android")?,
                device_model: r.get("device_model")?,
                screen: r.get("screen")?,
                stack: r.get("stack")?,
                breadcrumbs: r.get("breadcrumbs")?,
                free_mb: r.get("free_mb")?,
                total_mb: r.get("total_mb")?,
            })
        })?
        .collect::<Result<_, _>>()?;
    let Some(latest) = rows.first() else {
        return Ok(None);
    };
    let crumbs = match latest.breadcrumbs.as_deref() {
        Some(t) if !t.is_empty() => serde_json::from_str::<Value>(t).unwrap_or(json!([])),
        _ => json!([]),
    };
    let occ: Vec<Value> = rows
        .iter()
        .take(DETAIL_OCCURRENCES)
        .map(|r| {
            json!({"occurred_at": r.occurred_at, "received_at": r.received_at, "kind": r.kind,
                   "app_version": r.app_version, "build": r.build, "android": r.android,
                   "device_model": r.device_model, "screen": r.screen})
        })
        .collect();
    let col = |f: fn(&Row) -> &String| rows.iter().map(|r| f(r).clone()).collect::<Vec<_>>();
    g.insert("stack".into(), json!(latest.stack));
    g.insert("breadcrumbs".into(), crumbs);
    g.insert(
        "memory".into(),
        json!({"free_mb": latest.free_mb, "total_mb": latest.total_mb}),
    );
    g.insert("occurrences".into(), Value::Array(occ));
    g.insert("android_versions".into(), most_common(&col(|r| &r.android)));
    g.insert(
        "device_models".into(),
        most_common(&col(|r| &r.device_model)),
    );
    g.insert("screens".into(), most_common(&col(|r| &r.screen)));
    Ok(Some(Value::Object(g)))
}

/// `ack(c, rid)`.
pub fn ack(c: &Connection, rid: &str, now: &Ts) -> ApiResult<bool> {
    let Some(g) = find_group(c, rid, now)? else {
        return Ok(false);
    };
    let id = g
        .get("id")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    c.execute(
        "UPDATE diag_groups SET acked_at=? WHERE id=?",
        params![iso(now), id],
    )?;
    Ok(true)
}

/// `ack_all(c)` -> number of groups acknowledged.
pub fn ack_all(c: &Connection, now: &Ts) -> ApiResult<usize> {
    let open: Vec<String> = group_rows(c, now)?
        .iter()
        .filter(|g| !is_acked(g))
        .map(|g| {
            g.get("id")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string()
        })
        .collect();
    let ts = iso(now);
    for gid in &open {
        c.execute(
            "UPDATE diag_groups SET acked_at=? WHERE id=?",
            params![ts, gid],
        )?;
    }
    Ok(open.len())
}

fn s<'a>(m: &'a Map<String, Value>, k: &str) -> &'a str {
    m.get(k).and_then(|v| v.as_str()).unwrap_or("")
}

fn disp(v: Option<&Value>) -> String {
    match v {
        Some(Value::String(t)) => t.clone(),
        Some(Value::Null) | None => "None".into(),
        Some(o) => o.to_string(),
    }
}

/// Python `str.splitlines()` for already cleaned text.
fn splitlines(t: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let mut start = 0;
    let mut it = t.char_indices().peekable();
    while let Some((i, ch)) = it.next() {
        let brk = matches!(
            ch,
            '\n' | '\r'
                | '\x0b'
                | '\x0c'
                | '\x1c'
                | '\x1d'
                | '\x1e'
                | '\u{85}'
                | '\u{2028}'
                | '\u{2029}'
        );
        if brk {
            out.push(&t[start..i]);
            let mut end = i + ch.len_utf8();
            if ch == '\r' {
                if let Some((j, '\n')) = it.peek().copied() {
                    it.next();
                    end = j + 1;
                }
            }
            start = end;
        }
    }
    if start < t.len() {
        out.push(&t[start..]);
    }
    out
}

fn pairs(v: Option<&Value>) -> String {
    v.and_then(|x| x.as_array())
        .map(|a| {
            a.iter()
                .map(|x| format!("{} x{}", disp(x.get("value")), disp(x.get("count"))))
                .collect::<Vec<_>>()
                .join(", ")
        })
        .unwrap_or_default()
}

fn truthy(v: Option<&Value>) -> bool {
    match v {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => !s.is_empty(),
        Some(Value::Array(a)) => !a.is_empty(),
        Some(Value::Object(o)) => !o.is_empty(),
        Some(Value::Number(n)) => n.as_f64() != Some(0.0),
    }
}

/// `export_text(c, include_acked)`: plain text built only from stored, already redacted rows.
pub fn export_text(c: &Connection, include_acked: bool, now: &Ts) -> ApiResult<String> {
    let groups: Vec<Map<String, Value>> = group_rows(c, now)?
        .into_iter()
        .filter(|g| include_acked || !is_acked(g))
        .collect();
    let mut out = vec![format!(
        "GymBuddy problem reports, exported {}Z ({} group(s), {}; redacted, no user content)",
        &iso(now)[..19],
        groups.len(),
        if include_acked {
            "all"
        } else {
            "unacknowledged only"
        }
    )];
    if groups.is_empty() {
        out.push("No problem reports.".into());
    }
    for g in &groups {
        let d = match detail(c, s(g, "id"), now)? {
            Some(Value::Object(m)) => m,
            _ => g.clone(),
        };
        out.push(String::new());
        let et = if s(g, "error_type").is_empty() {
            "-"
        } else {
            s(g, "error_type")
        };
        out.push(format!(
            "== [{}] {} {}   x{} on {} device(s){}",
            s(g, "id"),
            s(g, "kind"),
            et,
            disp(g.get("count")),
            disp(g.get("devices")),
            if is_acked(g) { "   (acknowledged)" } else { "" }
        ));
        let vers: Vec<String> = g
            .get("app_versions")
            .and_then(|v| v.as_array())
            .map(|a| {
                a.iter()
                    .filter_map(|x| x.as_str().map(str::to_string))
                    .collect()
            })
            .unwrap_or_default();
        let vers = if vers.is_empty() {
            "-".to_string()
        } else {
            vers.join(", ")
        };
        out.push(format!(
            "first {}   last {}   app versions: {}",
            crate::redact::cut(s(g, "first_seen"), 19),
            crate::redact::cut(s(g, "last_seen"), 19),
            vers
        ));
        let screen = if s(g, "screen").is_empty() {
            "-"
        } else {
            s(g, "screen")
        };
        out.push(format!(
            "screen: {}   fingerprint: {}",
            screen,
            s(g, "fingerprint")
        ));
        if truthy(d.get("android_versions")) {
            out.push(format!(
                "android: {}   devices: {}",
                pairs(d.get("android_versions")),
                pairs(d.get("device_models"))
            ));
        }
        let msg = if s(g, "message").is_empty() {
            "-"
        } else {
            s(g, "message")
        };
        out.push(format!("message: {msg}"));
        if truthy(d.get("stack")) {
            out.push("stack (latest):".into());
            for ln in splitlines(s(&d, "stack")).into_iter().take(60) {
                out.push(format!("    {ln}"));
            }
        }
        if truthy(d.get("breadcrumbs")) {
            let bs: Vec<String> = d
                .get("breadcrumbs")
                .and_then(|v| v.as_array())
                .map(|a| {
                    a.iter()
                        .map(|b| format!("{}:{}", disp(b.get("kind")), disp(b.get("name"))))
                        .collect()
                })
                .unwrap_or_default();
            out.push(format!("breadcrumbs (oldest first): {}", bs.join(" > ")));
        }
        if let Some(Value::Object(mem)) = d.get("memory") {
            if !matches!(mem.get("free_mb"), None | Some(Value::Null)) {
                let total = if truthy(mem.get("total_mb")) {
                    disp(mem.get("total_mb"))
                } else {
                    "?".into()
                };
                out.push(format!(
                    "memory: {} MB free of {} MB",
                    disp(mem.get("free_mb")),
                    total
                ));
            }
        }
    }
    Ok(out.join("\n") + "\n")
}

// ------------------------------------------------------------------------------------------------ label corrections
/// `ingest_corrections`: no user or device is stored; the dedupe key is one-way.
pub fn ingest_corrections(
    c: &Connection,
    user_id: &str,
    items: &[Option<CleanCorrection>],
    now: &Ts,
) -> ApiResult<Value> {
    let (mut acc, mut dup, mut rej) = (0, 0, 0);
    let rec = iso(now);
    for it in items {
        let Some(r) = it else {
            rej += 1;
            continue;
        };
        let key = util::sha256_hex(format!("gymbuddy-lc|{user_id}|{}", r.client_id));
        let n = c
            .prepare_cached(
                "INSERT OR IGNORE INTO label_corrections(dedupe_key, barcode, app_version, engine, photos, parsed, \
                 confirmed, corrected, occurred_at, received_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
            )?
            .execute(params![
                key,
                r.barcode,
                r.app_version,
                r.engine,
                pyjson::dumps_utf8(&r.photos),
                pyjson::dumps_utf8(&r.parsed),
                pyjson::dumps_utf8(&r.confirmed),
                pyjson::dumps(&r.corrected),
                r.occurred_at,
                rec
            ])?;
        if n == 1 {
            acc += 1;
        } else {
            dup += 1;
        }
    }
    let total: i64 = c.query_row("SELECT COUNT(*) FROM label_corrections", [], |r| r.get(0))?;
    if total > CORR_ROWS_CAP {
        c.execute(
            "DELETE FROM label_corrections WHERE id IN (SELECT id FROM label_corrections ORDER BY id LIMIT ?)",
            params![total - CORR_ROWS_CAP],
        )?;
    }
    Ok(counts(acc, dup, rej))
}

/// `GET /admin/label-corrections` -> `{records, labels, latest_at}`.
pub fn corrections_summary(c: &Connection) -> ApiResult<Value> {
    let v = c.query_row(
        "SELECT COUNT(*) AS n, COUNT(DISTINCT barcode) AS b, MAX(received_at) AS last FROM label_corrections",
        [],
        |r| Ok(json!({"records": r.get::<_, i64>("n")?, "labels": r.get::<_, i64>("b")?, "latest_at": r.get::<_, Option<String>>("last")?})),
    )?;
    Ok(v)
}

/// `accuracy(c)`: every stored record through `compute_accuracy`.
pub fn accuracy(c: &Connection) -> ApiResult<Value> {
    let mut recs = Vec::new();
    let mut st =
        c.prepare_cached("SELECT barcode, parsed, confirmed, corrected, occurred_at FROM label_corrections ORDER BY id")?;
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        let load = |col: &str, def: &str| -> Option<Value> {
            let t: Option<String> = r.get(col).ok()?;
            let t = t
                .filter(|x| !x.is_empty())
                .unwrap_or_else(|| def.to_string());
            serde_json::from_str(&t).ok()
        };
        let (Some(p), Some(cf), Some(corr)) = (
            load("parsed", "{}"),
            load("confirmed", "{}"),
            load("corrected", "[]"),
        ) else {
            continue;
        };
        recs.push(json!({"barcode": r.get::<_, String>("barcode")?, "parsed": p, "confirmed": cf, "corrected": corr,
                         "occurred_at": r.get::<_, String>("occurred_at")?}));
    }
    Ok(clean::compute_accuracy(&recs, 15))
}
