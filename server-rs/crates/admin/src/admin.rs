//! /admin core (admin.py, SPEC 10). Every value-returning function here is ALSO what the /control mirrors call
//! (SPEC 10b: identical JSON).
use crate::checkin;
use gb_core::invites;
use gb_core::prelude::*;
use gb_core::time;
use serde::de::Deserializer;
use std::time::Instant;

// ------------------------------------------------------------------------------------------------- bodies
#[derive(Deserialize)]
pub struct RegBody {
    pub mode: String,
}

/// pydantic lax `Optional[float]`: null, a number, or a numeric string.
fn opt_lax_float<'de, D: Deserializer<'de>>(d: D) -> Result<Option<f64>, D::Error> {
    let v = Value::deserialize(d)?;
    match v {
        Value::Null => Ok(None),
        Value::Number(n) => Ok(n.as_f64()),
        Value::Bool(b) => Ok(Some(if b { 1.0 } else { 0.0 })),
        Value::String(s) => {
            s.trim().parse::<f64>().map(Some).map_err(|_| {
                serde::de::Error::custom("invalid type: Input should be a valid number")
            })
        }
        _ => Err(serde::de::Error::custom(
            "invalid type: Input should be a valid number",
        )),
    }
}

#[derive(Deserialize, Default)]
pub struct InviteBody {
    #[serde(default)]
    pub label: String,
    #[serde(default, deserialize_with = "opt_lax_float")]
    pub expires_in_hours: Option<f64>,
}

#[derive(Deserialize)]
pub struct DeleteUserBody {
    pub confirm: String,
}

/// `POST /admin/users/{uid}/delete` (and /control, level FULL): SPEC 6b, no password, the typed word.
pub async fn delete_user_v(st: &AppState, uid: String, body: DeleteUserBody) -> ApiResult<Value> {
    if body.confirm != gb_core::account::CONFIRM_WORD {
        return Err(ApiError::detail(400, "confirm must be DELETE"));
    }
    gb_core::account::delete_account(st, &uid, "server owner")
        .await?
        .ok_or_else(|| ApiError::detail(404, "no such user"))
}

#[derive(Deserialize)]
pub struct PwBody {
    pub password: String,
}

#[derive(Deserialize)]
pub struct DisabledBody {
    #[serde(deserialize_with = "lax_bool")]
    pub disabled: bool,
}

#[derive(Deserialize)]
pub struct PurgeBody {
    pub scope: String,
    #[serde(default)]
    pub user_id: Option<String>,
    #[serde(default, deserialize_with = "lax_bool")]
    pub confirm: bool,
}

#[derive(Deserialize)]
pub struct LogsQ {
    pub n: Option<i64>,
    pub level: Option<String>,
    pub cat: Option<String>,
    pub since: Option<i64>,
    pub q: Option<String>,
}

#[derive(Deserialize)]
pub struct PreviewQ {
    pub user_id: Option<String>,
}

fn emit(st: &AppState, msg: &str) {
    st.logbook.emit("INFO", "admin", msg);
}

// ------------------------------------------------------------------------------------------------- status
pub async fn status_v(st: &AppState) -> ApiResult<Value> {
    let v = st.read_version().await;
    let cfg = crate::mcp::read_config(st);
    let ts = st.tailscale_info();
    let mut tsv = Map::new();
    for k in [
        "installed",
        "state",
        "ip",
        "dns_name",
        "url",
        "name_url",
        "funnel",
    ] {
        tsv.insert(k.into(), ts.get(k).cloned().unwrap_or(Value::Null));
    }
    let feedback_new = st
        .db
        .read(|c| {
            Ok(
                c.prepare_cached("SELECT COUNT(*) FROM feedback WHERE deleted=0 AND status='new'")?
                    .query_row([], |r| r.get::<_, i64>(0))?,
            )
        })
        .await?;
    let media_bytes = gb_files::media_total_bytes(st).await?;
    let version = v.get("version").cloned().unwrap_or(Value::Null);
    let build = v.get("build").cloned().unwrap_or(Value::Null);
    Ok(json!({
        "running": true, "version": version, "uptime_s": st.uptime_s(), "port": st.cfg.port,
        "lan_url": st.lan_url(), "tailscale": tsv, "addresses": st.addresses(true),
        "registration": st.registration_state(false).0,
        "devices_connected": st.clients.active_count(),
        "feedback_new": feedback_new, "media_bytes": media_bytes,
        "mcp": {"enabled": cfg.get("enabled"), "tools": cfg.get("tools"), "writes_enabled": cfg.get("writes_enabled")},
        "apk": {"published": st.cfg.apk_path().is_file(), "version": version, "build": build},
    }))
}

// ------------------------------------------------------------------------------------------- registration
pub async fn registration_get_v(st: &AppState) -> ApiResult<Value> {
    let (mode, explicit, seen) = st.registration_state(false);
    let n = st.db.read(invites::active_count).await?;
    Ok(
        json!({"mode": mode, "explicit": explicit, "public_seen": seen,
              "modes": gb_core::settings::REG_MODES, "active_invites": n}),
    )
}

pub async fn registration_set_v(st: &AppState, body: RegBody) -> ApiResult<Value> {
    if !gb_core::settings::REG_MODES.contains(&body.mode.as_str()) {
        return Err(ApiError::detail(400, "mode must be open, invite or closed"));
    }
    let mut patch = Map::new();
    patch.insert("registration".into(), json!(body.mode));
    st.update_settings(patch)?;
    emit(st, &format!("registration mode set to {}", body.mode));
    registration_get_v(st).await
}

pub async fn invites_list_v(st: &AppState) -> ApiResult<Value> {
    Ok(Value::Array(st.db.read(invites::list_invites).await?))
}

pub async fn invites_create_v(st: &AppState, body: Option<InviteBody>) -> ApiResult<Value> {
    let body = body.unwrap_or_default();
    let mut exp = None;
    if let Some(h) = body.expires_in_hours {
        if !(h > 0.0 && h <= 24.0 * 365.0) {
            return Err(ApiError::detail(
                400,
                "expires_in_hours must be between 0 and 8760",
            ));
        }
        let micros = (h * 3600.0 * 1e6).round() as i64;
        exp = Some(time::iso(
            &(time::now() + chrono::Duration::microseconds(micros)),
        ));
    }
    let label = invites::clean_label(&body.label);
    let inv = st
        .db
        .write(move |c| invites::create_invite(c, &label, exp.as_deref()))
        .await?;
    emit(
        st,
        &format!("invite created (id {})", inv["id"].as_str().unwrap_or("")),
    ); // never the code
    Ok(inv)
}

pub async fn invites_revoke_v(st: &AppState, iid: String) -> ApiResult<Value> {
    let iid2 = iid.clone();
    match st
        .db
        .write(move |c| invites::revoke_invite_view(c, &iid2))
        .await?
    {
        Some(v) => {
            emit(st, &format!("invite {iid} revoked"));
            Ok(v)
        }
        None => Err(ApiError::detail(404, "no such invite")),
    }
}

// ------------------------------------------------------------------------------------------------- users
fn recovery_locked(locked_until: Option<String>) -> bool {
    match locked_until {
        Some(lu) if lu == "9999-12-31T00:00:00.000000Z" => true,
        Some(lu) if !lu.is_empty() => match time::parse_ts(&lu) {
            Some(until) => until > time::now(),
            None => false,
        },
        _ => false,
    }
}

pub async fn users_v(st: &AppState) -> ApiResult<Value> {
    // the in-memory "last seen" of a signed-in phone (Python _user_seen): newest tracked client of that user
    let mut mem: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    for c in st.clients.active() {
        if let (Some(u), Some(ls)) = (c["username"].as_str(), c["last_seen"].as_str()) {
            let e = mem.entry(u.to_string()).or_insert_with(|| ls.to_string());
            if ls > e.as_str() {
                *e = ls.to_string();
            }
        }
    }
    let rows = st
        .db
        .read(move |c| {
            let mut out = Vec::new();
            let users: Vec<(String, Map<String, Value>)> = {
                let mut q = c.prepare_cached("SELECT * FROM users ORDER BY created_at")?;
                let rows = q.query_map([], |r| {
                    let mut m = Map::new();
                    m.insert("username".into(), r.v("username")?);
                    m.insert("created_at".into(), r.v("created_at")?);
                    m.insert("disabled".into(), json!(r.b("disabled")?));
                    for k in ["contrib_products", "contrib_photos", "last_contrib_at"] {
                        m.insert(k.into(), r.v(k).unwrap_or(Value::Null));
                    }
                    Ok((r.get::<_, String>("id")?, m))
                })?;
                rows.collect::<Result<Vec<_>, _>>()?
            };
            for (uid, u) in users {
                let one = |sql: &str| -> rusqlite::Result<Value> {
                    c.prepare_cached(sql)?.query_row([&uid], |r| r.v_idx(0))
                };
                let cnt = |t: &str| -> rusqlite::Result<i64> {
                    c.prepare_cached(&format!("SELECT COUNT(*) FROM {t} WHERE user_id=? AND deleted=0"))?
                        .query_row([&uid], |r| r.get(0))
                };
                let (sessions, planned, running, done) = checkin::session_counts(c, &uid)?;
                let seen = one("SELECT MAX(created_at) FROM auth_tokens WHERE user_id=?")?;
                let items = one("SELECT COUNT(*) FROM vault_items WHERE user_id=?")?;
                let vbytes = one("SELECT COALESCE(SUM(size),0) FROM vault_items WHERE user_id=?")?;
                let vmedia = one("SELECT COALESCE(SUM(bytes),0) FROM vault_media WHERE user_id=?")?;
                let last_up: Option<String> = c
                    .prepare_cached("SELECT last_upload_at FROM vault_meta WHERE user_id=?")?
                    .query_row([&uid], |r| r.get(0))
                    .optional()?
                    .flatten();
                let rec: Option<Option<String>> = c
                    .prepare_cached("SELECT locked_until FROM vault_recovery WHERE user_id=?")?
                    .query_row([&uid], |r| r.get(0))
                    .optional()?;
                let devices = one("SELECT COUNT(*) FROM devices WHERE user_id=? AND revoked_at IS NULL")?;
                let fb_new = one("SELECT COUNT(*) FROM feedback WHERE user_id=? AND deleted=0 AND status='new'")?;
                let username = u["username"].as_str().unwrap_or("").to_string();
                out.push((username, json!({
                    "vault_items": items, "vault_bytes": vbytes, "vault_media_bytes": vmedia,
                    "vault_last_upload_at": last_up,
                    "recovery_exists": rec.is_some(), "recovery_locked": recovery_locked(rec.flatten()),
                    "devices": devices, "id": uid, "username": u["username"], "created_at": u["created_at"],
                    "last_seen": seen, "notes": cnt("notes")?, "sessions": sessions, "planned": planned,
                    "running": running, "done": done, "routines": cnt("routines")?, "disabled": u["disabled"],
                    "contrib_products": u["contrib_products"], "contrib_photos": u["contrib_photos"],
                    "last_contrib_at": u["last_contrib_at"], "feedback_new": fb_new,
                })));
            }
            Ok(out)
        })
        .await?;
    Ok(Value::Array(
        rows.into_iter()
            .map(|(name, mut v)| {
                if let Some(ls) = mem.get(&name) {
                    v["last_seen"] = json!(ls);
                }
                v
            })
            .collect(),
    ))
}

trait RowIdx {
    fn v_idx(&self, i: usize) -> rusqlite::Result<Value>;
}

impl RowIdx for rusqlite::Row<'_> {
    fn v_idx(&self, i: usize) -> rusqlite::Result<Value> {
        use rusqlite::types::ValueRef;
        Ok(match self.get_ref(i)? {
            ValueRef::Null => Value::Null,
            ValueRef::Integer(n) => json!(n),
            ValueRef::Real(f) => pyjson::float_value(f),
            ValueRef::Text(t) => Value::String(String::from_utf8_lossy(t).into_owned()),
            ValueRef::Blob(_) => Value::Null,
        })
    }
}

fn user_exists(c: &rusqlite::Connection, uid: &str) -> ApiResult<String> {
    c.prepare_cached("SELECT username FROM users WHERE id=?")?
        .query_row([uid], |r| r.get::<_, String>(0))
        .optional()?
        .ok_or_else(|| ApiError::detail(404, "no such user"))
}

pub async fn reset_password_v(st: &AppState, uid: String, body: PwBody) -> ApiResult<Value> {
    let n = body.password.chars().count();
    if !(6..=256).contains(&n) {
        return Err(ApiError::detail(400, "password must be 6-256 characters"));
    }
    let pw = gb_core::auth::hash_pw_async(body.password).await;
    let name = st
        .db
        .write(move |c| {
            let name = user_exists(c, &uid)?;
            c.prepare_cached("UPDATE users SET pw_hash=? WHERE id=?")?
                .execute(params![pw, uid])?;
            c.prepare_cached("DELETE FROM auth_tokens WHERE user_id=?")?
                .execute([&uid])?;
            gb_core::auth::revoke_user_devices(c, &uid, &now_iso())?;
            Ok(name)
        })
        .await?;
    emit(st, &format!("password reset for user {name}"));
    Ok(json!({"ok": true}))
}

pub async fn set_disabled_v(st: &AppState, uid: String, body: DisabledBody) -> ApiResult<Value> {
    let d = body.disabled;
    let name = st
        .db
        .write(move |c| {
            let name = user_exists(c, &uid)?;
            c.prepare_cached("UPDATE users SET disabled=? WHERE id=?")?
                .execute(params![d as i64, uid])?;
            if d {
                c.prepare_cached("DELETE FROM auth_tokens WHERE user_id=?")?
                    .execute([&uid])?;
                gb_core::auth::revoke_user_devices(c, &uid, &now_iso())?;
            }
            Ok(name)
        })
        .await?;
    emit(
        st,
        &format!("user {name} {}", if d { "disabled" } else { "enabled" }),
    );
    Ok(json!({"ok": true, "disabled": d}))
}

// ------------------------------------------------------------------------------------------------- purge
/// Python `_purge_uids`: scope all -> every user (an EMPTY list = all, as Python `uids=None`), user -> [user_id].
async fn purge_uids(st: &AppState, scope: &str, user_id: Option<String>) -> ApiResult<Vec<String>> {
    if scope == "all" {
        return Ok(Vec::new());
    }
    if scope != "user" {
        return Err(ApiError::detail(400, "scope must be 'all' or 'user'"));
    }
    let Some(uid) = user_id.filter(|u| !u.is_empty()) else {
        return Err(ApiError::detail(400, "user_id required for scope 'user'"));
    };
    let u2 = uid.clone();
    st.db.read(move |c| user_exists(c, &u2)).await?;
    Ok(vec![uid])
}

pub async fn purge_preview_v(st: &AppState, user_id: Option<String>) -> ApiResult<Value> {
    let has = user_id.as_deref().map(|u| !u.is_empty()).unwrap_or(false);
    let uids = purge_uids(st, if has { "user" } else { "all" }, user_id).await?;
    gb_files::purge_preview(st, uids).await
}

pub async fn purge_v(st: &AppState, body: PurgeBody) -> ApiResult<Value> {
    if !body.confirm {
        return Err(ApiError::detail(400, "confirm must be true"));
    }
    let uids = purge_uids(st, &body.scope, body.user_id).await?;
    let res = gb_files::purge_users(st, uids).await?;
    emit(
        st,
        &format!(
            "purge executed: scope={} {}",
            body.scope,
            pyjson::dumps(&res["deleted"])
        ),
    );
    Ok(res)
}

// ------------------------------------------------------------------------------------------------- backups
/// Manual backup; returns the written file.
pub async fn backup_file(st: &AppState) -> ApiResult<std::path::PathBuf> {
    let (data, db) = (st.cfg.data.clone(), st.cfg.db_path.clone());
    let r = tokio::task::spawn_blocking(move || gb_core::backup::manual_backup(&data, &db)).await?;
    r.map_err(|e| {
        let (kind, msg) = e
            .split_once(": ")
            .map(|(a, b)| (a.to_string(), b.to_string()))
            .unwrap_or(("Error".into(), e));
        ApiError::Internal { kind, message: msg }
    })
}

pub async fn backup_v(st: &AppState) -> ApiResult<Value> {
    let dest = backup_file(st).await?;
    let shown = st
        .cfg
        .repo_root
        .as_ref()
        .and_then(|r| dest.strip_prefix(r).ok())
        .map(|rel| {
            rel.components()
                .map(|c| c.as_os_str().to_string_lossy().into_owned())
                .collect::<Vec<_>>()
                .join("/")
        })
        .unwrap_or_else(|| dest.display().to_string());
    emit(st, &format!("backup written: {shown}"));
    Ok(json!({"path": shown}))
}

pub async fn backups_v(st: &AppState) -> ApiResult<Value> {
    let data = st.cfg.data.clone();
    let list = tokio::task::spawn_blocking(move || gb_core::backup::list_backups(&data)).await?;
    let last = crate::ast(st).backup_error.lock().clone();
    Ok(json!({"backups": list, "keep_daily": gb_core::backup::KEEP_DAILY, "last_error": last}))
}

// ------------------------------------------------------------------------------------- logs, errors, stats
pub fn logs_v(st: &AppState, q: LogsQ) -> ApiResult<Value> {
    let n = q.n.unwrap_or(200).clamp(1, 2000) as usize;
    let min = match &q.level {
        None => gb_core::logbook::level_num("INFO").unwrap_or(1),
        Some(l) => gb_core::logbook::level_num(&l.to_uppercase())
            .ok_or_else(|| ApiError::detail(400, "level must be DEBUG, INFO, WARN or ERROR"))?,
    };
    if let Some(c) = &q.cat {
        if !gb_core::logbook::CATS.contains(&c.as_str()) {
            return Err(ApiError::detail(
                400,
                format!("cat must be one of {}", gb_core::logbook::CATS.join(", ")),
            ));
        }
    }
    let cat = q.cat.as_deref().filter(|c| !c.is_empty());
    let since = q.since.unwrap_or(0).max(0) as u64;
    let (events, next, lines) = st.logbook.query(n, min, cat, since, q.q.as_deref());
    Ok(json!({"lines": lines, "events": events, "next_seq": next}))
}

pub fn errors_v(st: &AppState) -> Value {
    st.logbook.errors_list()
}

pub fn error_v(st: &AppState, eid: &str) -> ApiResult<Value> {
    st.logbook
        .error_get(eid)
        .ok_or_else(|| ApiError::detail(404, "no such error"))
}

pub fn error_ack_v(st: &AppState, eid: &str) -> ApiResult<Value> {
    if !st.logbook.error_ack(eid) {
        return Err(ApiError::detail(404, "no such error"));
    }
    Ok(json!({"ok": true}))
}

pub fn errors_ack_all_v(st: &AppState) -> Value {
    json!({"ok": true, "acked": st.logbook.errors_ack_all()})
}

pub fn activity_v(st: &AppState) -> Value {
    let state = crate::ast(st).tunnel.state_name();
    st.logbook.activity(state)
}

fn round_to(v: f64, digits: i32) -> Value {
    let p = 10f64.powi(digits);
    pyjson::float_value((v * p).round() / p)
}

fn dir_mb(st: &AppState, p: std::path::PathBuf) -> f64 {
    let a = crate::ast(st);
    let key = p.display().to_string();
    if let Some((t, v)) = a.dir_cache.lock().get(&key) {
        if t.elapsed().as_secs() < 30 {
            return *v;
        }
    }
    let v = ((util::dir_size(&p) as f64 / 1048576.0) * 100.0).round() / 100.0;
    a.dir_cache.lock().insert(key, (Instant::now(), v));
    v
}

/// Host cpu % from /proc/stat deltas (Linux); None elsewhere.
fn host_cpu(st: &AppState) -> Option<f64> {
    let t = std::fs::read_to_string("/proc/stat").ok()?;
    let line = t.lines().next()?;
    let nums: Vec<u64> = line
        .split_whitespace()
        .skip(1)
        .filter_map(|x| x.parse().ok())
        .collect();
    if nums.len() < 4 {
        return None;
    }
    let idle = nums[3] + nums.get(4).copied().unwrap_or(0);
    let total: u64 = nums.iter().sum();
    let a = crate::ast(st);
    let mut last = a.host_cpu_last.lock();
    let prev = last.replace((idle, total));
    let (pi, pt) = prev?;
    if total <= pt {
        return None;
    }
    Some(100.0 * (1.0 - (idle.saturating_sub(pi)) as f64 / (total - pt) as f64))
}

pub async fn stats_v(st: &AppState) -> ApiResult<Value> {
    let st2 = st.clone();
    let devices = st.clients.active_count();
    Ok(tokio::task::spawn_blocking(move || {
        let st = st2;
        let a = crate::ast(&st);
        let now = gb_core::tracking::now_f();
        let cpu = gb_core::sysinfo::process_cpu_s().unwrap_or(0.0);
        let cpu_pct = {
            let mut l = a.cpu_last.lock();
            let dt = (now - l.0).max(1e-3);
            let pct = 100.0 * (cpu - l.1) / dt;
            *l = (now, cpu);
            pct
        };
        let db = ["", "-wal", "-shm"]
            .iter()
            .filter_map(|s| {
                let mut p = st.cfg.db_path.as_os_str().to_owned();
                p.push(s);
                std::fs::metadata(std::path::PathBuf::from(p)).ok().map(|m| m.len())
            })
            .sum::<u64>() as f64
            / 1048576.0;
        let free = gb_core::sysinfo::disk_free_bytes(&st.cfg.data).map(|b| round_to(b as f64 / 1073741824.0, 2));
        let mem = gb_core::sysinfo::memory();
        let gib = 1073741824.0;
        let host = json!({
            "cpu_pct": host_cpu(&st).map(|v| round_to(v, 1)),
            "ram_used_gb": mem.map(|m| round_to(m.total.saturating_sub(m.available) as f64 / gib, 2)),
            "ram_total_gb": mem.map(|m| round_to(m.total as f64 / gib, 2)),
        });
        json!({
            "uptime_s": st.uptime_s(), "pid": std::process::id(), "cpu_pct": round_to(cpu_pct, 1),
            "rss_mb": gb_core::sysinfo::rss_bytes().map(|b| round_to(b as f64 / 1048576.0, 1)),
            "threads": gb_core::sysinfo::thread_count(), "db_mb": round_to(db, 2),
            "vault_mb": pyjson::float_value(dir_mb(&st, st.cfg.data.join("vault"))),
            "media_mb": pyjson::float_value(dir_mb(&st, st.cfg.data.join("media"))),
            "disk_free_gb": free, "host": host, "devices_connected": devices,
        })
    })
    .await?)
}

/// `POST /admin/shutdown` and `/control/shutdown`: answer first, then stop gracefully (the server crate stops
/// within 8 s; `on_shutdown` stops the tunnel by its own PID).
pub fn shutdown_v(st: &AppState) -> Value {
    let st = st.clone();
    tokio::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(300)).await;
        st.logbook
            .emit("INFO", "admin", "shutdown requested via control API");
        st.request_shutdown();
    });
    json!({"ok": true})
}

// ------------------------------------------------------------------------------------------------- handlers
async fn h_status(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(status_v(&st).await?))
}
async fn h_tunnel(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::tunnel::status(&st).await?))
}
async fn h_tunnel_start(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::tunnel::start(&st).await?))
}
async fn h_tunnel_stop(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::tunnel::stop(&st).await?))
}
async fn h_reg_get(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(registration_get_v(&st).await?))
}
async fn h_reg_set(
    State(st): State<AppState>,
    JsonBody(b): JsonBody<RegBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(registration_set_v(&st, b).await?))
}
async fn h_inv_list(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(invites_list_v(&st).await?))
}
async fn h_inv_create(
    State(st): State<AppState>,
    OptJsonBody(b): OptJsonBody<InviteBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(invites_create_v(&st, b).await?))
}
async fn h_inv_revoke(
    State(st): State<AppState>,
    Path(iid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(invites_revoke_v(&st, iid).await?))
}
async fn h_clients(State(st): State<AppState>) -> Json<Value> {
    Json(Value::Array(st.clients.active()))
}
async fn h_shutdown(State(st): State<AppState>) -> Json<Value> {
    Json(shutdown_v(&st))
}
async fn h_users(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(users_v(&st).await?))
}
async fn h_delete_user(
    State(st): State<AppState>,
    Path(uid): Path<String>,
    JsonBody(b): JsonBody<DeleteUserBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(delete_user_v(&st, uid, b).await?))
}
async fn h_reset(
    State(st): State<AppState>,
    Path(uid): Path<String>,
    JsonBody(b): JsonBody<PwBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(reset_password_v(&st, uid, b).await?))
}
async fn h_disabled(
    State(st): State<AppState>,
    Path(uid): Path<String>,
    JsonBody(b): JsonBody<DisabledBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(set_disabled_v(&st, uid, b).await?))
}
async fn h_preview(State(st): State<AppState>, Q(q): Q<PreviewQ>) -> ApiResult<Json<Value>> {
    Ok(Json(purge_preview_v(&st, q.user_id).await?))
}
async fn h_purge(
    State(st): State<AppState>,
    JsonBody(b): JsonBody<PurgeBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(purge_v(&st, b).await?))
}
async fn h_backup(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(backup_v(&st).await?))
}
async fn h_backups(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(backups_v(&st).await?))
}
async fn h_logs(State(st): State<AppState>, Q(q): Q<LogsQ>) -> ApiResult<Json<Value>> {
    Ok(Json(logs_v(&st, q)?))
}
async fn h_errors(State(st): State<AppState>) -> Json<Value> {
    Json(errors_v(&st))
}
async fn h_errors_ack_all(State(st): State<AppState>) -> Json<Value> {
    Json(errors_ack_all_v(&st))
}
async fn h_error(State(st): State<AppState>, Path(eid): Path<String>) -> ApiResult<Json<Value>> {
    Ok(Json(error_v(&st, &eid)?))
}
async fn h_error_ack(
    State(st): State<AppState>,
    Path(eid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(error_ack_v(&st, &eid)?))
}
/// `GET /admin/errors/ack_all` falls into `GET /admin/errors/{eid}` in FastAPI.
async fn h_error_named_ack_all(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(error_v(&st, "ack_all")?))
}
async fn h_activity(State(st): State<AppState>) -> Json<Value> {
    Json(activity_v(&st))
}
async fn h_stats(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(stats_v(&st).await?))
}

// ------------------------------------------------------------------------------- feedback, check-ins
const FEEDBACK_STATUSES: [&str; 3] = ["new", "seen", "done"];

#[derive(Deserialize)]
struct FeedbackQ {
    user_id: Option<String>,
    status: Option<String>,
}

async fn h_feedback(State(st): State<AppState>, Q(q): Q<FeedbackQ>) -> ApiResult<Json<Value>> {
    if let Some(s) = &q.status {
        if !FEEDBACK_STATUSES.contains(&s.as_str()) {
            return Err(ApiError::detail(400, "status must be new, seen or done"));
        }
    }
    let rows = st
        .db
        .read(move |c| {
            let mut sql = String::from("SELECT f.*, u.username FROM feedback f JOIN users u ON u.id=f.user_id WHERE f.deleted=0");
            let mut args: Vec<String> = Vec::new();
            if let Some(u) = q.user_id.filter(|u| !u.is_empty()) {
                sql.push_str(" AND f.user_id=?");
                args.push(u);
            }
            if let Some(s) = q.status.filter(|s| !s.is_empty()) {
                sql.push_str(" AND f.status=?");
                args.push(s);
            }
            sql.push_str(" ORDER BY f.created_at DESC");
            let mut stmt = c.prepare(&sql)?;
            let rows = stmt.query_map(rusqlite::params_from_iter(args.iter()), |r| {
                let voice = match pyjson::loads_or(r.os("voice")?.as_deref().filter(|s| !s.is_empty()), json!([])) {
                    Value::Array(a) => Value::Array(a),
                    _ => json!([]),
                };
                Ok(json!({"user_id": r.v("user_id")?, "username": r.v("username")?, "id": r.v("id")?,
                          "kind": r.v("kind")?, "message": r.v("message")?, "voice": voice,
                          "app_version": r.v("app_version")?, "screen": r.v("screen")?,
                          "created_at": r.v("created_at")?, "status": r.v("status")?}))
            })?;
            Ok(rows.collect::<Result<Vec<_>, _>>()?)
        })
        .await?;
    Ok(Json(Value::Array(rows)))
}

#[derive(Deserialize)]
struct StatusBody {
    status: String,
}

async fn h_feedback_status(
    State(st): State<AppState>,
    Path((user_id, fid)): Path<(String, String)>,
    JsonBody(b): JsonBody<StatusBody>,
) -> ApiResult<Json<Value>> {
    if !FEEDBACK_STATUSES.contains(&b.status.as_str()) {
        return Err(ApiError::detail(400, "status must be new, seen or done"));
    }
    let s = b.status.clone();
    let n = st
        .db
        .write(move |c| {
            Ok(c.prepare_cached(
                "UPDATE feedback SET status=?, server_modified=? WHERE user_id=? AND id=?",
            )?
            .execute(params![s, now_iso(), user_id, fid])?)
        })
        .await?;
    if n == 0 {
        return Err(ApiError::detail(404, "no such feedback"));
    }
    Ok(Json(json!({"ok": true, "status": b.status})))
}

#[derive(Deserialize)]
struct CheckinQ {
    user_id: Option<String>,
    limit: Option<i64>,
}

async fn h_checkins(State(st): State<AppState>, Q(q): Q<CheckinQ>) -> ApiResult<Json<Value>> {
    let limit = q.limit.unwrap_or(50).clamp(1, 500) as usize;
    let rows = st
        .db
        .read(move |c| {
            let mut sql = String::from(
                "SELECT w.*, u.username FROM workouts w JOIN users u ON u.id=w.user_id \
                 WHERE w.deleted=0 AND w.extra LIKE '%\"checkin\"%'",
            );
            let mut args: Vec<String> = Vec::new();
            if let Some(u) = q.user_id.filter(|u| !u.is_empty()) {
                sql.push_str(" AND w.user_id=?");
                args.push(u);
            }
            sql.push_str(" ORDER BY COALESCE(NULLIF(w.start_at,''), w.date, w.updated_at) DESC");
            let mut stmt = c.prepare(&sql)?;
            let mut it = stmt.query(rusqlite::params_from_iter(args.iter()))?;
            let mut out = Vec::new();
            while let Some(r) = it.next()? {
                let extra: Value = match serde_json::from_str(r.os("extra")?.as_deref().filter(|s| !s.is_empty()).unwrap_or("{}")) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                let Some(eo) = extra.as_object() else { continue };
                let Some(ci) = checkin::clean_checkin(eo.get("checkin")) else { continue };
                if !checkin::checkin_nonempty(&ci) {
                    continue;
                }
                out.push(json!({"user_id": r.v("user_id")?, "username": r.v("username")?, "workout_id": r.v("id")?,
                                "name": r.v("name")?, "date": r.v("date")?, "body_weight_kg": ci["body_weight_kg"],
                                "note": ci["note"], "photos": ci["photos"], "voice": ci["voice"], "videos": ci["videos"]}));
                if out.len() >= limit {
                    break;
                }
            }
            Ok(out)
        })
        .await?;
    Ok(Json(Value::Array(rows)))
}

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/admin/status", get(h_status))
        .route("/admin/tunnel", get(h_tunnel))
        .route("/admin/tunnel/start", post(h_tunnel_start))
        .route("/admin/tunnel/stop", post(h_tunnel_stop))
        .route("/admin/registration", get(h_reg_get).post(h_reg_set))
        .route("/admin/invites", get(h_inv_list).post(h_inv_create))
        .route("/admin/invites/:iid/revoke", post(h_inv_revoke))
        .route("/admin/invites/:iid", delete(h_inv_revoke))
        .route("/admin/clients", get(h_clients))
        .route("/admin/shutdown", post(h_shutdown))
        .route("/admin/users", get(h_users))
        .route("/admin/users/:uid/reset-password", post(h_reset))
        .route("/admin/users/:uid/disabled", post(h_disabled))
        .route("/admin/users/:uid/delete", post(h_delete_user))
        .route("/admin/purge/preview", get(h_preview))
        .route("/admin/purge", post(h_purge))
        .route("/admin/backup", post(h_backup))
        .route("/admin/backups", get(h_backups))
        .route("/admin/logs", get(h_logs))
        .route("/admin/errors", get(h_errors))
        .route(
            "/admin/errors/ack_all",
            post(h_errors_ack_all).get(h_error_named_ack_all),
        )
        .route("/admin/errors/:eid", get(h_error))
        .route("/admin/errors/:eid/ack", post(h_error_ack))
        .route("/admin/activity", get(h_activity))
        .route("/admin/stats", get(h_stats))
        .route("/admin/feedback", get(h_feedback))
        .route(
            "/admin/feedback/:user_id/:fid/status",
            post(h_feedback_status),
        )
        .route("/admin/checkins", get(h_checkins))
}
