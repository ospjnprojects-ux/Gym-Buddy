//! The CONTROL LAYER (control.py, SPEC 13): the /control/* routes for paired control devices, the transport gate,
//! device-token authentication with levels WATCH < CONTROL < FULL (re-read from the database on every call), the
//! anonymous pairing doors and the audit trail. Mirrors call the very same functions as /admin (SPEC 10b).
use crate::admin::{self, DisabledBody, InviteBody, LogsQ, PreviewQ, PurgeBody, PwBody, RegBody};
use crate::ctl_admin::{lan_http_allowed, norm_operator, remote_enabled};
use axum::extract::{FromRequestParts, MatchedPath, Request};
use axum::middleware::Next;
use gb_core::auth::{bearer_of, clean_device_name};
use gb_core::prelude::*;
use gb_core::time;
use http::request::Parts;
use http::HeaderMap;
use std::sync::{Arc, OnceLock};

pub const LEVELS: [&str; 3] = ["watch", "control", "full"];
pub const PAIR_ALPHABET: &str = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
pub const PAIR_LEN: usize = 10;
pub const PAIR_TTL_S: i64 = 300;
pub const PAIR_MAX_ACTIVE: i64 = 20;
pub const PENDING_TTL_S: i64 = 24 * 3600;
const TOKEN_PREFIX: &str = "gbc_";
const TOKEN_MAX_LEN: usize = 200;
const RATE_IP: (usize, f64) = (240, 60.0);
const RATE_DEVICE: (usize, f64) = (120, 60.0);
const RATE_PAIR: (usize, f64) = (10, 600.0);
const RATE_FAIL: (usize, f64) = (20, 300.0);
const RATE_CODE_FAIL_GLOBAL: (usize, f64) = (60, 3600.0);
const DEVICE_TOUCH_S: i64 = 60;
const AUDIT_KEEP: i64 = 50000;
const AUDIT_MAX_N: i64 = 500;
const LOCK_AFTER: i64 = 5;
const LOCK_FIRST_S: i64 = 60;
const LOCK_MAX_S: i64 = 3600;
const SCRYPT_LOG_N: u8 = 15;

fn level_rank(l: &str) -> Option<u8> {
    match l {
        "watch" => Some(1),
        "control" => Some(2),
        "full" => Some(3),
        _ => None,
    }
}

// ------------------------------------------------------------------------------------------------ hashing
pub fn sha(s: &str, salt: &str) -> String {
    util::sha256_hex(format!("{salt}{s}"))
}

/// Dashes and whitespace removed, upper-cased.
pub fn norm_code(code: &str) -> String {
    code.chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .collect::<String>()
        .to_uppercase()
}

pub fn code_hash(code: &str) -> String {
    sha(&norm_code(code), "gymbuddy-pair:")
}

/// `scrypt$32768$8$1$<salt 16 B hex>$<key 32 B hex>`
pub fn hash_password(pw: &str) -> String {
    let salt = util::random_bytes(16);
    let key =
        gb_core::auth::scrypt_key(pw.as_bytes(), &salt, SCRYPT_LOG_N, 8, 1, 32).unwrap_or_default();
    format!(
        "scrypt${}$8$1${}${}",
        1u32 << SCRYPT_LOG_N,
        hex::encode(&salt),
        hex::encode(key)
    )
}

pub async fn hash_password_async(pw: String) -> String {
    tokio::task::spawn_blocking(move || hash_password(&pw))
        .await
        .unwrap_or_default()
}

/// Constant-time compare of the derived key; accepts N a power of two in [2^15, 2^22], r 1..32, p 1..16. Never panics.
pub fn verify_password(pw: &str, stored: &str) -> bool {
    let parts: Vec<&str> = stored.split('$').collect();
    if parts.len() != 6 || parts[0] != "scrypt" {
        return false;
    }
    let (Ok(n), Ok(r), Ok(p)) = (
        parts[1].parse::<u64>(),
        parts[2].parse::<u32>(),
        parts[3].parse::<u32>(),
    ) else {
        return false;
    };
    if !((1 << 15)..=(1 << 22)).contains(&n)
        || n & (n - 1) != 0
        || !(1..=32).contains(&r)
        || !(1..=16).contains(&p)
    {
        return false;
    }
    let (Ok(salt), Ok(want)) = (hex::decode(parts[4]), hex::decode(parts[5])) else {
        return false;
    };
    if want.is_empty() {
        return false;
    }
    let log_n = n.trailing_zeros() as u8;
    match gb_core::auth::scrypt_key(pw.as_bytes(), &salt, log_n, r, p, want.len()) {
        Some(got) => util::ct_eq(&got, &want),
        None => false,
    }
}

/// Verified against when the operator / code is unknown, so every attempt costs one scrypt.
fn dummy_hash() -> &'static str {
    static D: OnceLock<String> = OnceLock::new();
    D.get_or_init(|| hash_password(&util::token_urlsafe(16)))
}

/// Compute the dummy hash at start (so the first pairing attempt costs one scrypt, not two).
pub fn warm_up() {
    let _ = std::thread::Builder::new()
        .name("ctl-warm".into())
        .spawn(|| {
            let _ = dummy_hash();
        });
}

fn lock_seconds(failed: i64) -> i64 {
    if failed < LOCK_AFTER {
        return 0;
    }
    let exp = (failed - LOCK_AFTER).min(20) as u32;
    (LOCK_FIRST_S.saturating_mul(1i64 << exp)).min(LOCK_MAX_S)
}

fn coded(status: u16, code: &str, msg: &str) -> ApiError {
    ApiError::coded(status, code, msg)
}

fn forbidden() -> ApiError {
    coded(403, "forbidden", "not available")
}

// ------------------------------------------------------------------------------------------------ the gate
/// https only when every https signal present says https (X-Forwarded-Proto chain, Cf-Visitor).
fn https_of(h: &HeaderMap) -> bool {
    let mut signals = Vec::new();
    if let Some(xfp) = h.get("x-forwarded-proto") {
        let s = String::from_utf8_lossy(xfp.as_bytes()).into_owned();
        signals.push(s.split(',').all(|p| p.trim().eq_ignore_ascii_case("https")));
    }
    if let Some(cfv) = h.get("cf-visitor") {
        let s: String = String::from_utf8_lossy(cfv.as_bytes())
            .chars()
            .filter(|c| *c != ' ')
            .collect();
        signals.push(s.to_lowercase().contains("\"scheme\":\"https\""));
    }
    !signals.is_empty() && signals.iter().all(|x| *x)
}

fn limit(st: &AppState, key: String, spec: (usize, f64)) -> ApiResult<()> {
    let wait = st.limiter.hit(&key, spec.0, spec.1);
    if wait > 0 {
        return Err(
            coded(429, "rate_limited", "too many requests, try again later")
                .with_header("retry-after", wait.to_string()),
        );
    }
    Ok(())
}

/// Transport policy + per-address limits; runs first on every /control call. Returns the client kind.
fn gate(st: &AppState, info: &ReqInfo, h: &HeaderMap) -> ApiResult<&'static str> {
    let kind = info.kind;
    if kind != "local" {
        if !remote_enabled(st) {
            return Err(forbidden());
        }
        if kind == "tunnel" && !https_of(h) {
            return Err(coded(403, "https_required", "remote control needs https"));
        }
        if kind == "lan" && !lan_http_allowed(st) {
            return Err(coded(
                403,
                "https_required",
                "plain http on the local network is switched off",
            ));
        }
        let wait = st.limiter.check(
            &format!("ctl_fail|{}", info.client_ip),
            RATE_FAIL.0,
            RATE_FAIL.1,
        );
        if wait > 0 {
            return Err(coded(
                429,
                "rate_limited",
                "too many failed attempts, try again later",
            )
            .with_header("retry-after", wait.to_string()));
        }
        limit(st, format!("ctl_ip|{}", info.client_ip), RATE_IP)?;
    }
    Ok(kind)
}

fn note_failure(st: &AppState, info: &ReqInfo) {
    if info.kind != "local" {
        st.limiter.hit(
            &format!("ctl_fail|{}", info.client_ip),
            RATE_FAIL.0,
            RATE_FAIL.1,
        );
    }
}

pub struct CtlUser {
    pub device_id: String,
    pub operator_id: String,
    pub operator: String,
    pub device: String,
    pub level: String,
}

async fn authenticate(st: &AppState, token: &str) -> ApiResult<Option<CtlUser>> {
    if token.is_empty() || token.chars().count() > TOKEN_MAX_LEN {
        return Ok(None);
    }
    let th = sha(token, "");
    let row = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached(
                "SELECT d.id, d.operator_id, d.level, d.status, d.last_seen_at, d.name, o.name AS operator, \
                 o.disabled AS op_disabled FROM control_devices d JOIN operators o ON o.id=d.operator_id \
                 WHERE d.token_hash=?",
            )?
            .query_row([th], |r| {
                Ok((
                    CtlUser {
                        device_id: r.s("id")?,
                        operator_id: r.s("operator_id")?,
                        operator: r.s("operator")?,
                        device: r.s("name")?,
                        level: r.s("level")?,
                    },
                    r.s("status")?,
                    r.b("op_disabled")?,
                    r.os("last_seen_at")?,
                ))
            })
            .optional()?)
        })
        .await?;
    let Some((u, status, op_disabled, last_seen)) = row else {
        return Ok(None);
    };
    if status != "approved" || op_disabled || level_rank(&u.level).is_none() {
        return Ok(None);
    }
    let now = time::now();
    let limit_ts = time::iso(&(now - chrono::Duration::seconds(DEVICE_TOUCH_S)));
    if last_seen
        .as_deref()
        .map(|l| l < limit_ts.as_str())
        .unwrap_or(true)
    {
        let (did, now_s) = (u.device_id.clone(), time::iso(&now));
        let _ = st
            .db
            .write(move |c| {
                c.prepare_cached(
                    "UPDATE control_devices SET last_seen_at=? WHERE id=? AND (last_seen_at IS NULL OR last_seen_at<?)",
                )?
                .execute(params![now_s, did, limit_ts])?;
                Ok(())
            })
            .await;
    }
    Ok(Some(u))
}

/// Filled by the first extractor of every /control route (state; then device / operator once authenticated);
/// read by the audit middleware after the answer.
#[derive(Clone, Default)]
pub struct AuditSlot(Arc<parking_lot::Mutex<SlotData>>);

#[derive(Default)]
pub struct SlotData {
    st: Option<AppState>,
    device: Option<String>,
    operator: Option<String>,
}

fn slot_state(parts: &Parts, st: &AppState) {
    if let Some(slot) = parts.extensions.get::<AuditSlot>() {
        slot.0.lock().st = Some(st.clone());
    }
}

/// A valid, approved device whose level is at least `L` (1 watch, 2 control, 3 full).
pub struct Ctl<const L: u8>(pub CtlUser);

#[axum::async_trait]
impl<const L: u8> FromRequestParts<AppState> for Ctl<L> {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Self::Rejection> {
        slot_state(parts, st);
        let info = ReqInfo::from_request_parts(parts, st).await?;
        gate(st, &info, &parts.headers)?;
        let tok = bearer_of(
            parts
                .headers
                .get(http::header::AUTHORIZATION)
                .and_then(|v| v.to_str().ok()),
        )
        .unwrap_or_default();
        let Some(u) = authenticate(st, &tok).await? else {
            note_failure(st, &info);
            return Err(
                coded(401, "unauthorized", "missing or invalid device token")
                    .with_header("www-authenticate", "Bearer"),
            );
        };
        if let Some(slot) = parts.extensions.get::<AuditSlot>() {
            let mut g = slot.0.lock();
            g.device = Some(u.device_id.clone());
            g.operator = Some(u.operator_id.clone());
        }
        limit(st, format!("ctl_dev|{}", u.device_id), RATE_DEVICE)?;
        if level_rank(&u.level).unwrap_or(0) < L {
            let need = LEVELS[(L.clamp(1, 3) - 1) as usize];
            return Err(coded(
                403,
                "level_too_low",
                &format!("this device may not do that (needs {need})"),
            ));
        }
        Ok(Ctl(u))
    }
}

type Watch = Ctl<1>;
type Control = Ctl<2>;
type Full = Ctl<3>;

/// The unauthenticated pair / claim doors: gate, then (non-local) the global bad-code brake and 10 attempts/600 s/IP.
pub struct OpenGate(pub ReqInfo);

#[axum::async_trait]
impl FromRequestParts<AppState> for OpenGate {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Self::Rejection> {
        slot_state(parts, st);
        let info = ReqInfo::from_request_parts(parts, st).await?;
        gate(st, &info, &parts.headers)?;
        if info.kind != "local" {
            let wait = st.limiter.check(
                "ctl_code_fail",
                RATE_CODE_FAIL_GLOBAL.0,
                RATE_CODE_FAIL_GLOBAL.1,
            );
            if wait > 0 {
                return Err(coded(
                    429,
                    "rate_limited",
                    "too many failed pairing attempts, try again later",
                )
                .with_header("retry-after", wait.to_string()));
            }
            limit(st, format!("ctl_pair|{}", info.client_ip), RATE_PAIR)?;
        }
        Ok(OpenGate(info))
    }
}

// ------------------------------------------------------------------------------------------------ audit
async fn audit_write(
    st: &AppState,
    device: Option<String>,
    operator: Option<String>,
    method: String,
    route: String,
    status: u16,
    kind: &'static str,
) {
    if (method == "GET" || method == "HEAD") && status < 400 {
        return; // routine successful reads would evict the changes and refusals
    }
    let method: String = method.chars().take(10).collect();
    let route: String = route.chars().take(120).collect();
    let _ = st
        .db
        .write(move |c| {
            c.prepare_cached(
                "INSERT INTO control_audit(ts,device_id,operator_id,method,route,status,client_kind) VALUES(?,?,?,?,?,?,?)",
            )?
            .execute(params![now_iso(), device, operator, method, route, status as i64, kind])?;
            let id = c.last_insert_rowid();
            if id % 500 == 0 {
                c.prepare_cached("DELETE FROM control_audit WHERE id <= ?")?.execute([id - AUDIT_KEEP])?;
            }
            Ok(())
        })
        .await;
}

/// Route layer of every /control route: one audit row per call (also refusals and 422s), never for an unknown path.
async fn audit_mw(mut req: Request, next: Next) -> Response {
    let method = req.method().as_str().to_string();
    let route = req
        .extensions()
        .get::<MatchedPath>()
        .map(|m| gb_core::logbook::template_of(m.as_str()))
        .unwrap_or_else(|| req.uri().path().to_string());
    let kind = req
        .extensions()
        .get::<ReqInfo>()
        .map(|i| i.kind)
        .unwrap_or("local");
    let slot = AuditSlot::default();
    req.extensions_mut().insert(slot.clone());
    let resp = next.run(req).await;
    let status = resp.status().as_u16();
    if status != 405 {
        let (st, device, operator) = {
            let mut g = slot.0.lock();
            (g.st.take(), g.device.take(), g.operator.take())
        };
        if let Some(st) = st {
            audit_write(&st, device, operator, method, route, status, kind).await;
        }
    }
    resp
}

pub async fn audit_list(st: &AppState, n: i64) -> ApiResult<Value> {
    let n = n.clamp(1, AUDIT_MAX_N);
    let rows = st
        .db
        .read(move |c| {
            let mut q = c.prepare_cached(
                "SELECT a.id, a.ts, a.method, a.route, a.status, a.client_kind, d.name AS device, \
                 o.name AS operator FROM control_audit a LEFT JOIN control_devices d ON d.id=a.device_id \
                 LEFT JOIN operators o ON o.id=a.operator_id ORDER BY a.id DESC LIMIT ?",
            )?;
            let rows = q.query_map([n], |r| {
                Ok(json!({"id": r.v("id")?, "ts": r.v("ts")?, "device": r.v("device")?, "operator": r.v("operator")?,
                          "method": r.v("method")?, "route": r.v("route")?, "status": r.v("status")?,
                          "client_kind": r.v("client_kind")?}))
            })?;
            Ok(rows.collect::<Result<Vec<_>, _>>()?)
        })
        .await?;
    Ok(json!({ "audit": rows }))
}

// ------------------------------------------------------------------------------------------------ pairing
fn bounded<'de, D: serde::Deserializer<'de>>(d: D, max: usize) -> Result<String, D::Error> {
    let s = String::deserialize(d)?;
    if s.chars().count() > max {
        return Err(serde::de::Error::custom(format!(
            "String should have at most {max} characters"
        )));
    }
    Ok(s)
}
fn max40<'de, D: serde::Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    bounded(d, 40)
}
fn max64<'de, D: serde::Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    bounded(d, 64)
}
fn max200<'de, D: serde::Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    bounded(d, 200)
}
fn max256<'de, D: serde::Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    bounded(d, 256)
}
fn opt_max64<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    let v = Option::<String>::deserialize(d)?;
    if v.as_ref().map(|s| s.chars().count() > 64).unwrap_or(false) {
        return Err(serde::de::Error::custom(
            "String should have at most 64 characters",
        ));
    }
    Ok(v)
}
fn level_field<'de, D: serde::Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    let s = String::deserialize(d)?;
    if !matches!(
        s.as_str(),
        "watch" | "control" | "full" | "WATCH" | "CONTROL" | "FULL"
    ) {
        return Err(serde::de::Error::custom("String should match pattern"));
    }
    Ok(s)
}
fn default_level() -> String {
    "watch".into()
}

#[derive(Deserialize)]
struct PairBody {
    #[serde(deserialize_with = "max40")]
    code: String,
    #[serde(deserialize_with = "max64")]
    operator: String,
    #[serde(deserialize_with = "max256")]
    password: String,
    #[serde(default, deserialize_with = "opt_max64")]
    device_name: Option<String>,
    #[serde(default = "default_level", deserialize_with = "level_field")]
    level: String,
}

#[derive(Deserialize)]
struct ClaimBody {
    #[serde(deserialize_with = "max64")]
    device_id: String,
    #[serde(deserialize_with = "max200")]
    claim_secret: String,
}

fn fail_pair() -> ApiError {
    coded(403, "pairing_failed", "pairing failed") // one answer for every reason
}

/// Operator login + pairing in one step; constant error; exactly one scrypt whatever the input. A wrong password
/// counts against the operator only when the pairing code itself was valid.
async fn pair(st: &AppState, b: PairBody, auto_approve: bool) -> ApiResult<Value> {
    let name = norm_operator(&b.operator);
    let level = b.level.to_lowercase();
    let level = if level_rank(&level).is_some() {
        level
    } else {
        "watch".into()
    };
    let dev_name = clean_device_name(b.device_name.as_deref());
    let a = crate::ast(st);
    let _g = a.pair_lock.lock().await;
    let now = time::now();
    let now_s = time::iso(&now);
    let ch = code_hash(&b.code);
    let (ch2, n2, name2) = (ch.clone(), now_s.clone(), name.clone());
    let (code_ok, op) = st
        .db
        .read(move |c| {
            let code_ok = c
                .prepare_cached("SELECT expires_at, used_at FROM control_pairings WHERE code_hash=?")?
                .query_row([&ch2], |r| Ok((r.s("expires_at")?, r.os("used_at")?)))
                .optional()?
                .map(|(exp, used)| used.map(|u| u.is_empty()).unwrap_or(true) && exp > n2)
                .unwrap_or(false);
            let op = c
                .prepare_cached("SELECT id, pw_hash, disabled, failed_count, locked_until FROM operators WHERE name=?")?
                .query_row([&name2], |r| Ok((r.s("id")?, r.s("pw_hash")?, r.b("disabled")?, r.i("failed_count")?, r.os("locked_until")?)))
                .optional()?;
            Ok((code_ok, op))
        })
        .await?;
    let usable = code_ok && op.is_some();
    let stored = if usable {
        op.as_ref().map(|o| o.1.clone()).unwrap_or_default()
    } else {
        dummy_hash().to_string()
    };
    let pw = b.password;
    let pw_ok = tokio::task::spawn_blocking(move || verify_password(&pw, &stored))
        .await
        .unwrap_or(false);
    if !code_ok {
        return Err(fail_pair());
    }
    let Some((op_id, _, disabled, failed, locked_until)) = op else {
        return Err(fail_pair());
    };
    if disabled {
        return Err(fail_pair());
    }
    if let Some(l) = locked_until.as_deref().and_then(time::parse_ts) {
        if l > now {
            return Err(fail_pair());
        }
    }
    if !pw_ok {
        let fails = failed + 1;
        let until = lock_seconds(fails);
        let lu = if until > 0 {
            Some(time::iso(&(now + chrono::Duration::seconds(until))))
        } else {
            None
        };
        let id2 = op_id.clone();
        st.db
            .write(move |c| {
                c.prepare_cached("UPDATE operators SET failed_count=?, locked_until=? WHERE id=?")?
                    .execute(params![fails, lu, id2])?;
                Ok(())
            })
            .await?;
        st.logbook.emit(
            "WARN",
            "admin",
            &format!("operator login failed ({fails} in a row)"),
        );
        return Err(fail_pair());
    }
    let level2 = level.clone();
    let out = st
        .db
        .write(move |c| {
            c.prepare_cached("UPDATE operators SET failed_count=0, locked_until=NULL WHERE id=?")?.execute([&op_id])?;
            let n = c
                .prepare_cached("UPDATE control_pairings SET used_at=? WHERE code_hash=? AND used_at IS NULL AND expires_at>?")?
                .execute(params![now_s, ch, now_s])?;
            if n != 1 {
                return Err(fail_pair()); // raced: somebody else used it first (rolls back the reset too)
            }
            let did = util::token_hex(8);
            if auto_approve {
                let token = format!("{TOKEN_PREFIX}{}", util::token_urlsafe(32));
                c.prepare_cached(
                    "INSERT INTO control_devices(id,operator_id,name,requested_level,level,status,claim_hash,\
                     token_hash,created_at,approved_at,claimed_at) VALUES(?,?,?,?,?,'approved',NULL,?,?,?,?)",
                )?
                .execute(params![did, op_id, dev_name, level2, level2, sha(&token, ""), now_s, now_s, now_s])?;
                Ok(json!({"device_id": did, "status": "approved", "level": level2, "token": token}))
            } else {
                let claim = util::token_urlsafe(24);
                c.prepare_cached(
                    "INSERT INTO control_devices(id,operator_id,name,requested_level,status,claim_hash,created_at) \
                     VALUES(?,?,?,?,'pending',?,?)",
                )?
                .execute(params![did, op_id, dev_name, level2, sha(&claim, ""), now_s])?;
                Ok(json!({"device_id": did, "claim_secret": claim, "status": "pending", "level": null}))
            }
        })
        .await?;
    st.logbook.emit(
        "INFO",
        "admin",
        &format!(
            "device paired ({}, requested {level})",
            if auto_approve {
                "approved on this PC"
            } else {
                "awaiting approval"
            }
        ),
    );
    Ok(out)
}

async fn claim(st: &AppState, device_id: String, secret: String) -> ApiResult<Value> {
    let did: String = device_id.chars().take(64).collect();
    let sec: String = secret.chars().take(200).collect();
    let out = st
        .db
        .write(move |c| {
            let r = c
                .prepare_cached(
                    "SELECT d.claim_hash, d.status, d.level, d.token_hash, o.disabled AS op_disabled FROM control_devices d \
                     JOIN operators o ON o.id=d.operator_id WHERE d.id=?",
                )?
                .query_row([&did], |r| Ok((r.os("claim_hash")?, r.s("status")?, r.os("level")?, r.os("token_hash")?, r.b("op_disabled")?)))
                .optional()?;
            let want = r
                .as_ref()
                .and_then(|x| x.0.clone())
                .filter(|h| !h.is_empty())
                .unwrap_or_else(|| sha("no-such-claim", ""));
            let same = util::ct_eq(sha(&sec, "").as_bytes(), want.as_bytes());
            let Some((_, status, level, token_hash, op_disabled)) = r else { return Err(forbidden()) };
            if !same || op_disabled || status == "revoked" {
                return Err(forbidden());
            }
            if status == "pending" {
                return Ok(json!({"status": "pending"}));
            }
            if token_hash.map(|t| !t.is_empty()).unwrap_or(false) {
                return Err(forbidden()); // the token was already handed out once
            }
            let token = format!("{TOKEN_PREFIX}{}", util::token_urlsafe(32));
            let now = now_iso();
            c.prepare_cached("UPDATE control_devices SET token_hash=?, claimed_at=?, claim_hash=NULL, last_seen_at=? WHERE id=?")?
                .execute(params![sha(&token, ""), now, now, did])?;
            Ok(json!({"status": "approved", "level": level, "token": token, "device_id": did}))
        })
        .await?;
    if out["status"] == "approved" {
        st.logbook.emit("INFO", "admin", "device token issued");
    }
    Ok(out)
}

async fn h_pair(
    State(st): State<AppState>,
    OpenGate(info): OpenGate,
    JsonBody(b): JsonBody<PairBody>,
) -> ApiResult<Json<Value>> {
    let local = info.kind == "local";
    match pair(&st, b, local).await {
        Ok(v) => Ok(Json(v)),
        Err(e) => {
            if !local {
                // a typo at this PC never feeds the brake that guards remote pairing
                note_failure(&st, &info);
                st.limiter.hit(
                    "ctl_code_fail",
                    RATE_CODE_FAIL_GLOBAL.0,
                    RATE_CODE_FAIL_GLOBAL.1,
                );
            }
            Err(e)
        }
    }
}

async fn h_claim(
    State(st): State<AppState>,
    OpenGate(info): OpenGate,
    JsonBody(b): JsonBody<ClaimBody>,
) -> ApiResult<Json<Value>> {
    match claim(&st, b.device_id, b.claim_secret).await {
        Ok(v) => Ok(Json(v)),
        Err(e) => {
            note_failure(&st, &info);
            Err(e)
        }
    }
}

// ------------------------------------------------------------------------------------------------ WATCH
async fn h_me(Ctl(u): Watch) -> Json<Value> {
    Json(json!({"device": u.device, "operator": u.operator, "level": u.level}))
}
async fn h_status(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::status_v(&st).await?))
}
async fn h_logs(_c: Watch, State(st): State<AppState>, Q(q): Q<LogsQ>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::logs_v(&st, q)?))
}
async fn h_errors(_c: Watch, State(st): State<AppState>) -> Json<Value> {
    Json(admin::errors_v(&st))
}
async fn h_error(
    _c: Watch,
    State(st): State<AppState>,
    Path(eid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::error_v(&st, &eid)?))
}
async fn h_activity(_c: Watch, State(st): State<AppState>) -> Json<Value> {
    Json(admin::activity_v(&st))
}
async fn h_stats(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::stats_v(&st).await?))
}
async fn h_users(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::users_v(&st).await?))
}
async fn h_audit(
    _c: Watch,
    State(st): State<AppState>,
    Q(q): Q<crate::ctl_admin::AuditQ>,
) -> ApiResult<Json<Value>> {
    Ok(Json(audit_list(&st, q.n.unwrap_or(100)).await?))
}
async fn h_labels(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(gb_labels::status(&st, false).await?))
}
async fn h_label(
    _c: Watch,
    State(st): State<AppState>,
    Path(bc): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(gb_labels::result_or_error(&st, &bc).await?))
}
/// GET /control/labels/read|cutout falls into GET /control/labels/{barcode} in FastAPI.
async fn h_label_read_get(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(gb_labels::result_or_error(&st, "read").await?))
}
async fn h_label_cutout_get(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(gb_labels::result_or_error(&st, "cutout").await?))
}

async fn h_label_image(
    _c: Watch,
    State(st): State<AppState>,
    Path((bc, which)): Path<(String, String)>,
) -> ApiResult<Response> {
    let mut p = None;
    if which == "cutout" || which == "clean" {
        p = gb_labels::image(&st, &bc, &which);
    } else if gb_core::gs1::is_role(&which) && util::is_barcode(&bc) {
        p = gb_core::gs1::photo_file(&st.cfg.data, &bc, &which);
        if p.is_none() {
            if let Some(eq) = gb_core::gs1::gs1_equivalent(&bc) {
                p = gb_core::gs1::photo_file(&st.cfg.data, &eq, &which);
            }
        }
    }
    let Some(p) = p else {
        return Err(ApiError::detail(404, "image not found"));
    };
    let mime = gb_core::gs1::mime_of(&p);
    let bytes = tokio::fs::read(&p)
        .await
        .map_err(|_| ApiError::detail(404, "image not found"))?;
    Ok((
        [
            (http::header::CONTENT_TYPE, mime),
            (http::header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (http::header::CACHE_CONTROL, "private, no-store"),
            (
                http::header::CONTENT_SECURITY_POLICY,
                "default-src 'none'; sandbox",
            ),
        ],
        bytes,
    )
        .into_response())
}

async fn h_reports(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(gb_reports::server_list(&st).await?))
}
async fn h_report(
    _c: Watch,
    State(st): State<AppState>,
    Path(rid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(gb_reports::server_detail(&st, &rid).await?))
}
/// GET /control/reports/ack_all falls into GET /control/reports/{rid} in FastAPI.
async fn h_report_ack_all_get(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(gb_reports::server_detail(&st, "ack_all").await?))
}

// ------------------------------------------------------------------------------------------------ CONTROL
#[derive(Deserialize)]
struct LabelsBody {
    #[serde(default)]
    barcode: Option<String>,
    #[serde(default, deserialize_with = "lax_bool")]
    all: bool,
}

fn labels_body(b: Option<LabelsBody>) -> ApiResult<Option<Value>> {
    match b {
        None => Ok(None),
        Some(b) => {
            if b.barcode
                .as_ref()
                .map(|s| s.chars().count() > 14)
                .unwrap_or(false)
            {
                return Err(ApiError::validation(
                    vec![json!("body"), json!("barcode")],
                    "String should have at most 14 characters",
                    "string_too_long",
                ));
            }
            Ok(Some(json!({"barcode": b.barcode, "all": b.all})))
        }
    }
}

async fn h_labels_read(
    _c: Control,
    State(st): State<AppState>,
    OptJsonBody(b): OptJsonBody<LabelsBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(
        gb_labels::trigger(&st, "read", labels_body(b)?, "control").await?,
    ))
}
async fn h_labels_cutout(
    _c: Control,
    State(st): State<AppState>,
    OptJsonBody(b): OptJsonBody<LabelsBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(
        gb_labels::trigger(&st, "cutout", labels_body(b)?, "control").await?,
    ))
}
async fn h_reports_ack_all(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(gb_reports::server_ack_all(&st).await?))
}
async fn h_report_ack(
    _c: Control,
    State(st): State<AppState>,
    Path(rid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(gb_reports::server_ack(&st, &rid).await?))
}
async fn h_errors_ack_all(_c: Control, State(st): State<AppState>) -> Json<Value> {
    Json(admin::errors_ack_all_v(&st))
}
/// GET /control/errors/ack_all falls into GET /control/errors/{eid} (WATCH) in FastAPI.
async fn h_error_ack_all_get(_c: Watch, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::error_v(&st, "ack_all")?))
}
async fn h_error_ack(
    _c: Control,
    State(st): State<AppState>,
    Path(eid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::error_ack_v(&st, &eid)?))
}
async fn h_backup(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    let dest = admin::backup_file(&st).await?;
    let name = dest
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    st.logbook
        .emit("INFO", "admin", &format!("backup written: {name}"));
    Ok(Json(json!({"ok": true, "name": name}))) // the file name only, never a path on the host
}
async fn h_backups(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::backups_v(&st).await?))
}
async fn h_tunnel(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::tunnel::status(&st).await?))
}
async fn h_tunnel_start(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::tunnel::start(&st).await?))
}
async fn h_tunnel_stop(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(crate::tunnel::stop(&st).await?))
}
async fn h_reg_get(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::registration_get_v(&st).await?))
}
async fn h_reg_set(
    _c: Control,
    State(st): State<AppState>,
    JsonBody(b): JsonBody<RegBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::registration_set_v(&st, b).await?))
}
async fn h_inv_list(_c: Control, State(st): State<AppState>) -> ApiResult<Json<Value>> {
    Ok(Json(admin::invites_list_v(&st).await?))
}
async fn h_inv_create(
    _c: Control,
    State(st): State<AppState>,
    OptJsonBody(b): OptJsonBody<InviteBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::invites_create_v(&st, b).await?))
}
async fn h_inv_revoke(
    _c: Control,
    State(st): State<AppState>,
    Path(iid): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::invites_revoke_v(&st, iid).await?))
}

// ------------------------------------------------------------------------------------------------ FULL
async fn h_user_disabled(
    _c: Full,
    State(st): State<AppState>,
    Path(uid): Path<String>,
    JsonBody(b): JsonBody<DisabledBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::set_disabled_v(&st, uid, b).await?))
}
async fn h_user_reset(
    _c: Full,
    State(st): State<AppState>,
    Path(uid): Path<String>,
    JsonBody(b): JsonBody<PwBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::reset_password_v(&st, uid, b).await?))
}
async fn h_user_delete(
    _c: Full,
    State(st): State<AppState>,
    Path(uid): Path<String>,
    JsonBody(b): JsonBody<admin::DeleteUserBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::delete_user_v(&st, uid, b).await?))
}
async fn h_shutdown(_c: Full, State(st): State<AppState>) -> Json<Value> {
    Json(admin::shutdown_v(&st))
}
async fn h_preview(
    _c: Full,
    State(st): State<AppState>,
    Q(q): Q<PreviewQ>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::purge_preview_v(&st, q.user_id).await?))
}
async fn h_purge(
    _c: Full,
    State(st): State<AppState>,
    JsonBody(b): JsonBody<PurgeBody>,
) -> ApiResult<Json<Value>> {
    Ok(Json(admin::purge_v(&st, b).await?))
}

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/control/pair", post(h_pair))
        .route("/control/pair/claim", post(h_claim))
        .route("/control/me", get(h_me))
        .route("/control/status", get(h_status))
        .route("/control/logs", get(h_logs))
        .route("/control/errors", get(h_errors))
        .route(
            "/control/errors/ack_all",
            post(h_errors_ack_all).get(h_error_ack_all_get),
        )
        .route("/control/errors/:eid", get(h_error))
        .route("/control/errors/:eid/ack", post(h_error_ack))
        .route("/control/activity", get(h_activity))
        .route("/control/stats", get(h_stats))
        .route("/control/users", get(h_users))
        .route("/control/audit", get(h_audit))
        .route("/control/labels", get(h_labels))
        .route(
            "/control/labels/read",
            post(h_labels_read).get(h_label_read_get),
        )
        .route(
            "/control/labels/cutout",
            post(h_labels_cutout).get(h_label_cutout_get),
        )
        .route("/control/labels/:barcode", get(h_label))
        .route("/control/labels/:barcode/image/:which", get(h_label_image))
        .route("/control/reports", get(h_reports))
        .route(
            "/control/reports/ack_all",
            post(h_reports_ack_all).get(h_report_ack_all_get),
        )
        .route("/control/reports/:rid", get(h_report))
        .route("/control/reports/:rid/ack", post(h_report_ack))
        .route("/control/backup", post(h_backup))
        .route("/control/backups", get(h_backups))
        .route("/control/tunnel", get(h_tunnel))
        .route("/control/tunnel/start", post(h_tunnel_start))
        .route("/control/tunnel/stop", post(h_tunnel_stop))
        .route("/control/registration", get(h_reg_get).post(h_reg_set))
        .route("/control/invites", get(h_inv_list).post(h_inv_create))
        .route("/control/invites/:iid/revoke", post(h_inv_revoke))
        .route("/control/users/:uid/disabled", post(h_user_disabled))
        .route("/control/users/:uid/reset-password", post(h_user_reset))
        .route("/control/users/:uid/delete", post(h_user_delete))
        .route("/control/shutdown", post(h_shutdown))
        .route("/control/purge/preview", get(h_preview))
        .route("/control/purge", post(h_purge))
        .route_layer(axum::middleware::from_fn(audit_mw))
}
