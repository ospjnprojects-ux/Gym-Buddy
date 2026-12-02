//! Phone accounts (SPEC 4): scrypt password hashes, bearer tokens (sha256 at rest), devices, and the request
//! extractors `AuthUser` (token only), `SyncUser` (token -> rate bucket -> 426) and `VaultUser`
//! (token -> 600/min/IP -> 300/min/user -> 426).
use crate::error::{ApiError, ApiResult};
use crate::net::ReqInfo;
use crate::state::AppState;
use crate::time::{self, now_iso};
use crate::util::{self, ct_eq, sha256_hex};
use axum::extract::FromRequestParts;
use http::request::Parts;
use http::HeaderMap;
use rusqlite::{params, OptionalExtension};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

pub const TOKEN_DAYS: i64 = 90;
pub const DEVICE_TOUCH_S: u64 = 60;

// ------------------------------------------------------------------------------------------ password hashes
/// `scrypt$<salt 16 B hex>$<key 64 B hex>`, N=2^14 r=8 p=1 dkLen 64 over the UTF-8 password.
pub fn hash_pw(pw: &str) -> String {
    let salt = util::random_bytes(16);
    let key = scrypt_key(pw.as_bytes(), &salt, 14, 8, 1, 64).unwrap_or_default();
    format!("scrypt${}${}", hex::encode(&salt), hex::encode(key))
}

pub fn scrypt_key(
    pw: &[u8],
    salt: &[u8],
    log_n: u8,
    r: u32,
    p: u32,
    len: usize,
) -> Option<Vec<u8>> {
    let params = scrypt::Params::new(log_n, r, p, len).ok()?;
    let mut out = vec![0u8; len];
    scrypt::scrypt(pw, salt, &params, &mut out).ok()?;
    Some(out)
}

/// Verify against a stored `scrypt$salt$key` (constant-time compare). Malformed -> false.
pub fn check_pw(pw: &str, stored: &str) -> bool {
    check_bytes(pw.as_bytes(), stored)
}

/// Same over raw bytes (vault recovery authToken).
pub fn check_bytes(pw: &[u8], stored: &str) -> bool {
    let parts: Vec<&str> = stored.split('$').collect();
    if parts.len() != 3 {
        return false;
    }
    let (Ok(salt), Ok(want)) = (hex::decode(parts[1]), hex::decode(parts[2])) else {
        return false;
    };
    if want.is_empty() {
        return false;
    }
    match scrypt_key(pw, &salt, 14, 8, 1, want.len()) {
        Some(got) => ct_eq(&got, &want),
        None => false,
    }
}

/// Hash for an unknown username, so a miss costs the same time as a hit.
pub fn dummy_hash() -> &'static str {
    static D: OnceLock<String> = OnceLock::new();
    D.get_or_init(|| hash_pw("dummy-password"))
}

/// Run scrypt on the blocking pool (never on the async workers).
pub async fn hash_pw_async(pw: String) -> String {
    tokio::task::spawn_blocking(move || hash_pw(&pw))
        .await
        .unwrap_or_default()
}

pub async fn check_pw_async(pw: String, stored: String) -> bool {
    tokio::task::spawn_blocking(move || check_pw(&pw, &stored))
        .await
        .unwrap_or(false)
}

// ------------------------------------------------------------------------------------------------- tokens
pub fn tok_hash(tok: &str) -> String {
    sha256_hex(tok.as_bytes())
}

/// Python `_bearer`: "Bearer <x>" (scheme case-insensitive, any whitespace). None when missing/malformed.
pub fn bearer_of(value: Option<&str>) -> Option<String> {
    let v = value?;
    let v = v.trim_start();
    let idx = v.find(char::is_whitespace)?;
    let (scheme, rest) = v.split_at(idx);
    let tok = rest.trim();
    if !scheme.eq_ignore_ascii_case("bearer") || tok.is_empty() {
        return None;
    }
    Some(tok.to_string())
}

pub fn bearer(headers: &HeaderMap) -> Option<String> {
    bearer_of(
        headers
            .get(http::header::AUTHORIZATION)
            .and_then(|v| v.to_str().ok()),
    )
}

pub fn clean_device_name(x: Option<&str>) -> String {
    let s: String = x
        .unwrap_or("")
        .chars()
        .filter(|c| !((*c as u32) < 0x20 || *c as u32 == 0x7f))
        .collect();
    let s: String = s.trim().chars().take(64).collect();
    if s.is_empty() {
        "Unknown device".into()
    } else {
        s
    }
}

pub fn new_device(
    c: &rusqlite::Connection,
    uid: &str,
    name: Option<&str>,
    now: &str,
    created: Option<&str>,
) -> ApiResult<String> {
    let did = util::token_hex(8);
    c.prepare_cached(
        "INSERT INTO devices(id,user_id,name,created_at,last_seen_at,revoked_at) VALUES(?,?,?,?,?,NULL)",
    )?
    .execute(params![did, uid, clean_device_name(name), created.unwrap_or(now), now])?;
    Ok(did)
}

/// New login = new token + new device row. Expired tokens and orphan devices are cleaned first.
pub fn issue_token_device(
    c: &rusqlite::Connection,
    uid: &str,
    device_name: Option<&str>,
) -> ApiResult<(String, String)> {
    let tok = util::token_urlsafe(32);
    let now_t = time::now();
    let now = time::iso(&now_t);
    let exp = time::iso(&(now_t + chrono::Duration::days(TOKEN_DAYS)));
    c.prepare_cached("DELETE FROM auth_tokens WHERE expires_at < ?")?
        .execute([&now])?;
    c.prepare_cached(
        "DELETE FROM devices WHERE id NOT IN (SELECT device_id FROM auth_tokens WHERE device_id IS NOT NULL)",
    )?
    .execute([])?;
    let did = new_device(c, uid, device_name, &now, None)?;
    c.prepare_cached("INSERT INTO auth_tokens(token_hash,user_id,created_at,expires_at,device_id) VALUES(?,?,?,?,?)")?
        .execute(params![tok_hash(&tok), uid, now, exp, did])?;
    Ok((tok, did))
}

pub fn revoke_user_devices(c: &rusqlite::Connection, uid: &str, now: &str) -> ApiResult<()> {
    c.prepare_cached("UPDATE devices SET revoked_at=? WHERE user_id=? AND revoked_at IS NULL")?
        .execute(params![now, uid])?;
    Ok(())
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum TokenState {
    Ok,
    Revoked,
    Invalid,
}

/// For the security middleware's early 401 (SPEC 2.4).
pub async fn token_state(st: &AppState, headers: &HeaderMap) -> TokenState {
    let Some(tok) = bearer(headers) else {
        return TokenState::Invalid;
    };
    let th = tok_hash(&tok);
    let r = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached(
                "SELECT u.disabled, t.expires_at, d.revoked_at FROM auth_tokens t JOIN users u ON u.id=t.user_id \
                 LEFT JOIN devices d ON d.id=t.device_id WHERE t.token_hash=?",
            )?
            .query_row([th], |r| {
                Ok((r.get::<_, Option<i64>>(0)?.unwrap_or(0), r.get::<_, String>(1)?, r.get::<_, Option<String>>(2)?))
            })
            .optional()?)
        })
        .await;
    match r {
        Ok(Some((disabled, exp, revoked))) => {
            if disabled != 0 || exp < now_iso() {
                TokenState::Invalid
            } else if revoked.as_deref().map(|s| !s.is_empty()).unwrap_or(false) {
                TokenState::Revoked
            } else {
                TokenState::Ok
            }
        }
        _ => TokenState::Invalid,
    }
}

/// Filled by the `AuthUser` extractor so client tracking learns the username without a second lookup.
#[derive(Clone, Default)]
pub struct UserSlot(pub std::sync::Arc<parking_lot::Mutex<Option<String>>>);

/// Username of a valid (not expired, not disabled) bearer, for client tracking (revocation not checked).
pub async fn bearer_username(st: &AppState, headers: &HeaderMap) -> Option<String> {
    let tok = bearer(headers)?;
    let th = tok_hash(&tok);
    let r = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached(
                "SELECT u.username, u.disabled, t.expires_at FROM auth_tokens t JOIN users u ON u.id=t.user_id \
                 WHERE t.token_hash=?",
            )?
            .query_row([th], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<i64>>(1)?.unwrap_or(0), r.get::<_, String>(2)?)))
            .optional()?)
        })
        .await
        .ok()??;
    if r.1 != 0 || r.2 < now_iso() {
        return None;
    }
    Some(r.0)
}

/// A signed-in phone user (token checked: 401 / device_revoked).
#[derive(Clone, Debug)]
pub struct AuthUser {
    pub id: String,
    pub username: String,
    pub device_id: String,
    pub token_hash: String,
}

/// Validate the bearer of `headers` (Python `current_user`).
pub async fn current_user(st: &AppState, headers: &HeaderMap) -> ApiResult<AuthUser> {
    let tok = bearer(headers).ok_or_else(ApiError::unauthorized)?;
    let th = tok_hash(&tok);
    let th2 = th.clone();
    let now = now_iso();
    let row = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached(
                "SELECT u.id, u.username, u.disabled, t.expires_at, t.created_at, t.device_id \
                 FROM auth_tokens t JOIN users u ON u.id=t.user_id WHERE t.token_hash=?",
            )?
            .query_row([th2], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<i64>>(2)?.unwrap_or(0),
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                    r.get::<_, Option<String>>(5)?,
                ))
            })
            .optional()?)
        })
        .await?;
    let Some((uid, username, disabled, exp, tcreated, did)) = row else {
        return Err(ApiError::unauthorized());
    };
    if disabled != 0 || exp < now {
        return Err(ApiError::unauthorized());
    }
    let did = match did {
        Some(d) => d,
        None => {
            // a token from before 0.13.0: adopt it as a device row on first use
            let (th3, uid2, now2) = (th.clone(), uid.clone(), now.clone());
            st.db
                .write(move |c| {
                    let cur: Option<Option<String>> = c
                        .prepare_cached("SELECT device_id FROM auth_tokens WHERE token_hash=?")?
                        .query_row([&th3], |r| r.get(0))
                        .optional()?;
                    if let Some(Some(d)) = cur {
                        return Ok(d);
                    }
                    let d = new_device(c, &uid2, Some("Earlier login"), &now2, Some(&tcreated))?;
                    c.prepare_cached("UPDATE auth_tokens SET device_id=? WHERE token_hash=?")?
                        .execute(params![d, th3])?;
                    Ok(d)
                })
                .await?
        }
    };
    let did2 = did.clone();
    let revoked: Option<Option<String>> = st
        .db
        .read(move |c| {
            Ok(
                c.prepare_cached("SELECT revoked_at FROM devices WHERE id=?")?
                    .query_row([did2], |r| r.get(0))
                    .optional()?,
            )
        })
        .await?;
    if let Some(Some(r)) = &revoked {
        if !r.is_empty() {
            return Err(ApiError::device_revoked());
        }
    }
    if revoked.is_some() {
        touch_device(st, &did);
    }
    Ok(AuthUser {
        id: uid,
        username,
        device_id: did,
        token_hash: th,
    })
}

/// `devices.last_seen_at`, written at most once a minute per device (fire and forget).
pub fn touch_device(st: &AppState, did: &str) {
    {
        let mut m = st.touch_times.lock();
        let now = Instant::now();
        if let Some(t) = m.get(did) {
            if now.duration_since(*t) < Duration::from_secs(DEVICE_TOUCH_S) {
                return;
            }
        }
        if m.len() > 10_000 {
            m.clear();
        }
        m.insert(did.to_string(), now);
    }
    let st = st.clone();
    let did = did.to_string();
    tokio::spawn(async move {
        let now_t = time::now();
        let now = time::iso(&now_t);
        let limit = time::iso(&(now_t - chrono::Duration::seconds(DEVICE_TOUCH_S as i64)));
        let _ = st
            .db
            .write(move |c| {
                c.prepare_cached(
                    "UPDATE devices SET last_seen_at=? WHERE id=? AND last_seen_at<?",
                )?
                .execute(params![now, did, limit])?;
                Ok(())
            })
            .await;
    });
}

/// Per-IP named bucket (local-direct exempt): 429 + Retry-After.
pub fn rate_limit(st: &AppState, info: &ReqInfo, name: &str) -> ApiResult<()> {
    if info.local_direct() {
        return Ok(());
    }
    let (n, w) = crate::limiter::rate(name);
    let wait = st.limiter.hit(&format!("{name}|{}", info.client_ip), n, w);
    if wait > 0 {
        return Err(ApiError::too_many(wait));
    }
    Ok(())
}

#[axum::async_trait]
impl FromRequestParts<AppState> for AuthUser {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Self::Rejection> {
        if let Some(u) = parts.extensions.get::<AuthUser>() {
            return Ok(u.clone());
        }
        let u = current_user(st, &parts.headers).await?;
        if let Some(slot) = parts.extensions.get::<UserSlot>() {
            *slot.0.lock() = Some(u.username.clone());
        }
        parts.extensions.insert(u.clone());
        Ok(u)
    }
}

/// `sync_user`: token (401) -> bucket ("products" for /api/products|ingredients|dishes_ref|nutrients, else "sync")
/// -> min_build (426).
#[derive(Clone, Debug)]
pub struct SyncUser(pub AuthUser);

#[axum::async_trait]
impl FromRequestParts<AppState> for SyncUser {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Self::Rejection> {
        let u = AuthUser::from_request_parts(parts, st).await?;
        let info = ReqInfo::from_request_parts(parts, st).await?;
        let p = parts.uri.path();
        let bucket = if [
            "/api/products",
            "/api/ingredients",
            "/api/dishes_ref",
            "/api/nutrients",
        ]
        .iter()
        .any(|x| p.starts_with(x))
        {
            "products"
        } else {
            "sync"
        };
        rate_limit(st, &info, bucket)?;
        st.check_min_build(&parts.headers).await?;
        Ok(SyncUser(u))
    }
}

pub const VAULT_USER_RATE: (usize, f64) = (300, 60.0);

/// `vault_user`: token -> 600/min/IP -> 300/min per user (all IPs) -> 426.
#[derive(Clone, Debug)]
pub struct VaultUser(pub AuthUser);

#[axum::async_trait]
impl FromRequestParts<AppState> for VaultUser {
    type Rejection = ApiError;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Self::Rejection> {
        let u = AuthUser::from_request_parts(parts, st).await?;
        let info = ReqInfo::from_request_parts(parts, st).await?;
        rate_limit(st, &info, "vault")?;
        if !info.local_direct() {
            let wait = st.limiter.hit(
                &format!("vault_user|{}", u.id),
                VAULT_USER_RATE.0,
                VAULT_USER_RATE.1,
            );
            if wait > 0 {
                return Err(ApiError::coded(
                    429,
                    "rate_limited",
                    "too many backup requests, try again shortly",
                )
                .with_header("retry-after", wait.to_string()));
            }
        }
        st.check_min_build(&parts.headers).await?;
        Ok(VaultUser(u))
    }
}
