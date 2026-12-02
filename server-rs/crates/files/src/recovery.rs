//! Vault recovery package (PIN + object, SPEC 8): the server keeps scrypt(authToken) (over the RAW token bytes,
//! `scrypt$<salt hex>$<key hex>`, N=2^14 r=8 p=1 dkLen 64), a random 32-byte secret released only after a correct
//! authToken, the public salt/params and an opaque blob. Guesses are serialised per user and rate-limited by the
//! escalating lock ladder. scrypt always runs on the blocking pool.
use crate::common::{b64_bytes, b64_out, dumps_compact, json_object};
use axum::extract::Request;
use gb_core::prelude::*;
use gb_core::time;
use parking_lot::Mutex;
use rusqlite::Connection;
use std::collections::HashMap;
use std::sync::{Arc, OnceLock};

pub const PERMANENT_AT: i64 = 20;
pub const PERMANENT_UNTIL: &str = "9999-12-31T00:00:00.000000Z";
pub const MAX_BLOB: usize = 8192;
pub const MAX_PARAMS: usize = 2048;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/api/vault/recovery",
            put(recovery_put).delete(recovery_delete),
        )
        .route("/api/vault/recovery/unlock", post(recovery_unlock))
        .route("/api/vault/recovery/status", get(recovery_status))
}

/// Lock a wrong guess earns at this fail count: None = permanent, 0 = none (only the exact thresholds lock).
pub fn lock_seconds_for(fails: i64) -> Option<i64> {
    if fails >= PERMANENT_AT {
        return None;
    }
    Some(match fails {
        5 => 60,
        7 => 600,
        9 => 3600,
        12 => 86400,
        _ => 0,
    })
}

pub struct LockState {
    pub locked: bool,
    pub permanent: bool,
    /// None when permanent.
    pub retry_after: Option<i64>,
}

pub fn lock_state(locked_until: Option<&str>, now: &time::Ts) -> LockState {
    let free = LockState {
        locked: false,
        permanent: false,
        retry_after: Some(0),
    };
    match locked_until {
        Some(PERMANENT_UNTIL) => LockState {
            locked: true,
            permanent: true,
            retry_after: None,
        },
        Some(lu) if !lu.is_empty() => {
            let Some(until) = time::parse_ts(lu) else {
                return free;
            };
            let left_us = (until - *now).num_microseconds().unwrap_or(i64::MAX);
            if left_us > 0 {
                let secs = (left_us + 999_999) / 1_000_000; // ceil
                LockState {
                    locked: true,
                    permanent: false,
                    retry_after: Some(secs),
                }
            } else {
                free
            }
        }
        _ => free,
    }
}

/// `{exists, locked}` flags (admin stats).
pub fn summary(c: &Connection, uid: &str) -> ApiResult<Value> {
    let r: Option<Option<String>> = c
        .prepare_cached("SELECT locked_until FROM vault_recovery WHERE user_id=?")?
        .query_row([uid], |r| r.get(0))
        .optional()?;
    Ok(match r {
        None => json!({"exists": false, "locked": false}),
        Some(lu) => {
            json!({"exists": true, "locked": lock_state(lu.as_deref(), &time::now()).locked})
        }
    })
}

fn bad(code: &str, msg: &str) -> ApiError {
    ApiError::coded(400, code, msg) // never echoes submitted values (they are secrets)
}

fn proof_hash(raw: &[u8]) -> String {
    util::sha256_hex(raw)
}

fn proof_matches(raw: Option<&Vec<u8>>, stored: &str) -> bool {
    match raw {
        Some(p) => util::ct_eq(proof_hash(p).as_bytes(), stored.as_bytes()),
        None => false,
    }
}

/// `scrypt$<salt 16 B hex>$<key 64 B hex>` over raw bytes (blocking pool).
async fn scrypt_hash(token: Vec<u8>) -> ApiResult<String> {
    Ok(tokio::task::spawn_blocking(move || {
        let salt = util::random_bytes(16);
        let key = gb_core::auth::scrypt_key(&token, &salt, 14, 8, 1, 64).unwrap_or_default();
        format!("scrypt${}${}", hex::encode(&salt), hex::encode(key))
    })
    .await?)
}

async fn body_object(req: Request) -> ApiResult<Option<Map<String, Value>>> {
    let bytes = gb_core::extract::read_body(req).await?;
    Ok(json_object(&bytes))
}

fn no_recovery() -> ApiError {
    ApiError::coded(
        404,
        "no_recovery",
        "no recovery package exists for this account",
    )
}

// ---------------------------------------------------------------------------------------------- PUT
enum PutOutcome {
    Version(i64),
    ProofRequired,
    BadProof,
}

async fn recovery_put(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    req: Request,
) -> ApiResult<Json<Value>> {
    let Some(b) = body_object(req).await? else {
        return Err(bad("bad_body", "send a JSON object"));
    };
    let salt = b64_bytes(b.get("salt"), 8, 64);
    let auth = b64_bytes(b.get("authToken"), 16, 128);
    let blob = b64_bytes(b.get("blob"), 1, MAX_BLOB);
    let (Some(_), Some(auth), Some(blob)) = (salt, auth, blob) else {
        return Err(bad(
            "bad_body",
            "salt (8-64 bytes), authToken (16-128 bytes) and blob are required base64",
        ));
    };
    let params = match b.get("params") {
        Some(p @ Value::Object(_)) if pyjson::dumps(p).len() <= MAX_PARAMS => p.clone(),
        _ => return Err(bad("bad_params", "params must be a small JSON object")),
    };
    let secret_in = b.get("secret").filter(|v| !v.is_null());
    let secret = match secret_in {
        Some(v) => match b64_bytes(Some(v), 32, 32) {
            Some(s) => s,
            None => {
                return Err(bad(
                    "bad_secret",
                    "secret must be exactly 32 bytes of base64 (or omit it)",
                ))
            }
        },
        None => util::random_bytes(32),
    };
    let new_proof = match b.get("new_proof").filter(|v| !v.is_null()) {
        Some(v) => match b64_bytes(Some(v), 16, 128) {
            Some(p) => Some(p),
            None => return Err(bad("bad_proof", "new_proof must be 16-128 bytes of base64")),
        },
        None => None,
    };
    let proof = b64_bytes(b.get("proof"), 16, 128);
    let salt_text = b
        .get("salt")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let params_text = dumps_compact(&params);
    let secret_b64 = b64_out(&secret);
    // scrypt before the write lock (it never depends on stored state)
    let auth_hash = scrypt_hash(auth).await?;
    let uid = u.id;
    let now = now_iso();
    let secret_store = secret_b64.clone();
    let out = st
        .db
        .write(move |tx| {
            let row: Option<(String, i64)> = tx
                .prepare_cached("SELECT proof_hash, version FROM vault_recovery WHERE user_id=?")?
                .query_row([&uid], |r| Ok((r.get::<_, Option<String>>(0)?.unwrap_or_default(), r.get::<_, Option<i64>>(1)?.unwrap_or(0))))
                .optional()?;
            match row {
                None => {
                    let Some(pr) = proof.as_ref() else { return Ok(PutOutcome::ProofRequired) };
                    tx.prepare_cached(
                        "INSERT INTO vault_recovery(user_id,auth_hash,salt,params,server_secret,blob,proof_hash,\
                         version,fails,locked_until,updated_at) VALUES(?,?,?,?,?,?,?,?,0,NULL,?)",
                    )?
                    .execute(params![uid, auth_hash, salt_text, params_text, secret_store, blob, proof_hash(pr), 1i64, now])?;
                    Ok(PutOutcome::Version(1))
                }
                Some((stored_proof, ver)) => {
                    if !proof_matches(proof.as_ref(), &stored_proof) {
                        return Ok(PutOutcome::BadProof);
                    }
                    let ver = ver + 1;
                    let ph = new_proof.as_ref().map(|p| proof_hash(p)).unwrap_or(stored_proof);
                    tx.prepare_cached(
                        "UPDATE vault_recovery SET auth_hash=?, salt=?, params=?, server_secret=?, blob=?, \
                         proof_hash=?, version=?, fails=0, locked_until=NULL, updated_at=? WHERE user_id=?",
                    )?
                    .execute(params![auth_hash, salt_text, params_text, secret_store, blob, ph, ver, now, uid])?;
                    Ok(PutOutcome::Version(ver))
                }
            }
        })
        .await?;
    match out {
        PutOutcome::ProofRequired => Err(bad("proof_required", "proof (16-128 bytes of base64) is required to create a package")),
        PutOutcome::BadProof => Err(ApiError::coded(
            403,
            "bad_proof",
            "a package already exists; replacing it needs the proof from a phone that holds the key",
        )),
        PutOutcome::Version(v) => {
            let mut m = Map::new();
            m.insert("version".into(), json!(v));
            if secret_in.is_none() {
                m.insert("secret".into(), json!(secret_b64)); // server-chosen S: the phone must re-wrap and replace
            }
            Ok(Json(Value::Object(m)))
        }
    }
}

// ------------------------------------------------------------------------------------------- unlock
/// One guess at a time per user (the fail counter can never be raced); entries are dropped when unused.
fn user_lock(uid: &str) -> Arc<tokio::sync::Mutex<()>> {
    static M: OnceLock<Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>> = OnceLock::new();
    let mut g = M.get_or_init(|| Mutex::new(HashMap::new())).lock();
    g.retain(|_, v| Arc::strong_count(v) > 1);
    g.entry(uid.to_string()).or_default().clone()
}

/// (auth_hash, fails, salt, params, blob, server_secret, version)
type RecRow = (String, i64, String, String, Option<Vec<u8>>, String, i64);

enum Guess {
    Ok(Value),
    Wrong {
        fails: i64,
        retry: Option<i64>,
        permanent: bool,
    },
    Gone,
    Changed,
}

async fn recovery_unlock(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    req: Request,
) -> ApiResult<Json<Value>> {
    let uid = u.id;
    let b = body_object(req).await?;
    let Some(tok) = b
        .as_ref()
        .and_then(|b| b64_bytes(b.get("authToken"), 16, 128))
    else {
        return Err(bad(
            "bad_body",
            "authToken (16-128 bytes of base64) is required",
        ));
    };
    let lock = user_lock(&uid);
    let _g = lock.lock().await;
    for _ in 0..3 {
        let u2 = uid.clone();
        let row: Option<(String, Option<String>, i64)> = st
            .db
            .read(move |c| {
                Ok(c.prepare_cached(
                    "SELECT auth_hash, locked_until, fails FROM vault_recovery WHERE user_id=?",
                )?
                .query_row([u2], |r| {
                    Ok((
                        r.get::<_, Option<String>>(0)?.unwrap_or_default(),
                        r.get::<_, Option<String>>(1)?,
                        r.get::<_, Option<i64>>(2)?.unwrap_or(0),
                    ))
                })
                .optional()?)
            })
            .await?;
        let Some((auth_hash, locked_until, fails)) = row else {
            return Err(no_recovery());
        };
        let now = time::now();
        let ls = lock_state(locked_until.as_deref(), &now);
        if ls.locked {
            let mut e = ApiError::coded(429, "locked", "too many wrong tries; unlocking is paused")
                .with("retry_after", json!(ls.retry_after))
                .with("permanent", ls.permanent)
                .with("fails", fails);
            if let Some(s) = ls.retry_after {
                e = e.with_header("retry-after", s.max(1).to_string()); // KNOWN_ISSUES K2
            }
            return Err(e);
        }
        let (t2, h2) = (tok.clone(), auth_hash.clone());
        let ok = tokio::task::spawn_blocking(move || gb_core::auth::check_bytes(&t2, &h2))
            .await
            .unwrap_or(false);
        let u3 = uid.clone();
        let res = st
            .db
            .write(move |tx| {
                let cur: Option<RecRow> = tx
                    .prepare_cached(
                        "SELECT auth_hash, fails, salt, params, blob, server_secret, version FROM vault_recovery WHERE user_id=?",
                    )?
                    .query_row([&u3], |r| {
                        Ok((
                            r.get::<_, Option<String>>(0)?.unwrap_or_default(),
                            r.get::<_, Option<i64>>(1)?.unwrap_or(0),
                            r.get::<_, Option<String>>(2)?.unwrap_or_default(),
                            r.get::<_, Option<String>>(3)?.unwrap_or_default(),
                            r.get::<_, Option<Vec<u8>>>(4)?,
                            r.get::<_, Option<String>>(5)?.unwrap_or_default(),
                            r.get::<_, Option<i64>>(6)?.unwrap_or(0),
                        ))
                    })
                    .optional()?;
                let Some((cur_hash, cur_fails, salt, params, blob, secret, version)) = cur else { return Ok(Guess::Gone) };
                if !util::ct_eq(cur_hash.as_bytes(), auth_hash.as_bytes()) {
                    return Ok(Guess::Changed); // the package was replaced while the guess was checked
                }
                if ok {
                    tx.prepare_cached("UPDATE vault_recovery SET fails=0, locked_until=NULL WHERE user_id=?")?.execute([&u3])?;
                    return Ok(Guess::Ok(json!({
                        "salt": salt,
                        "params": serde_json::from_str::<Value>(&params).unwrap_or(Value::Null),
                        "blob": b64_out(&blob.unwrap_or_default()),
                        "secret": secret,
                        "version": version,
                    })));
                }
                let fails = cur_fails + 1;
                let (until, retry, permanent) = match lock_seconds_for(fails) {
                    None => (Some(PERMANENT_UNTIL.to_string()), None, true),
                    Some(0) => (None, Some(0), false),
                    Some(s) => (Some(time::iso(&time::plus_seconds(&now, s))), Some(s), false),
                };
                tx.prepare_cached("UPDATE vault_recovery SET fails=?, locked_until=? WHERE user_id=?")?
                    .execute(params![fails, until, u3])?;
                Ok(Guess::Wrong { fails, retry, permanent })
            })
            .await?;
        match res {
            Guess::Ok(v) => return Ok(Json(v)),
            Guess::Gone => return Err(no_recovery()),
            Guess::Changed => continue,
            Guess::Wrong {
                fails,
                retry,
                permanent,
            } => {
                // identical answer whether the PIN or the object was the wrong part
                return Err(
                    ApiError::coded(401, "wrong_pin", "that PIN and object do not match")
                        .with("fails", fails)
                        .with("retry_after", json!(retry))
                        .with("permanent", permanent),
                );
            }
        }
    }
    Err(ApiError::coded(
        409,
        "busy",
        "the recovery package changed; try again",
    ))
}

// ------------------------------------------------------------------------------------- status, delete
async fn recovery_status(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
) -> ApiResult<Json<Value>> {
    let uid = u.id;
    let row = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached("SELECT version, fails, locked_until, salt, params FROM vault_recovery WHERE user_id=?")?
                .query_row([uid], |r| {
                    Ok((
                        r.get::<_, Option<i64>>(0)?.unwrap_or(0),
                        r.get::<_, Option<i64>>(1)?.unwrap_or(0),
                        r.get::<_, Option<String>>(2)?,
                        r.get::<_, Option<String>>(3)?.unwrap_or_default(),
                        r.get::<_, Option<String>>(4)?.unwrap_or_default(),
                    ))
                })
                .optional()?)
        })
        .await?;
    let Some((version, fails, locked_until, salt, params)) = row else {
        return Ok(Json(
            json!({"exists": false, "version": 0, "locked_until": null, "fails": 0, "retry_after": 0,
                              "permanent": false}),
        ));
    };
    let ls = lock_state(locked_until.as_deref(), &time::now());
    Ok(Json(json!({
        "exists": true,
        "version": version,
        "fails": fails,
        "salt": salt,
        "params": serde_json::from_str::<Value>(&params).unwrap_or(Value::Null),
        "locked_until": if ls.locked { json!(locked_until) } else { Value::Null },
        "retry_after": if ls.locked { json!(ls.retry_after) } else { json!(0) },
        "permanent": ls.permanent,
    })))
}

enum DelOutcome {
    Ok,
    Missing,
    BadProof,
}

async fn recovery_delete(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    req: Request,
) -> ApiResult<Json<Value>> {
    let b = body_object(req).await?;
    let pr = b.as_ref().and_then(|b| b64_bytes(b.get("proof"), 16, 128));
    let uid = u.id;
    let out = st
        .db
        .write(move |tx| {
            let row: Option<Option<String>> = tx
                .prepare_cached("SELECT proof_hash FROM vault_recovery WHERE user_id=?")?
                .query_row([&uid], |r| r.get(0))
                .optional()?;
            let Some(stored) = row else {
                return Ok(DelOutcome::Missing);
            };
            if !proof_matches(pr.as_ref(), stored.as_deref().unwrap_or("")) {
                return Ok(DelOutcome::BadProof);
            }
            tx.prepare_cached("DELETE FROM vault_recovery WHERE user_id=?")?
                .execute([&uid])?;
            Ok(DelOutcome::Ok)
        })
        .await?;
    match out {
        DelOutcome::Ok => Ok(Json(json!({"ok": true}))),
        DelOutcome::Missing => Err(no_recovery()),
        DelOutcome::BadProof => Err(ApiError::coded(
            403,
            "bad_proof",
            "deleting the package needs the proof from a phone that holds the key",
        )),
    }
}

// ------------------------------------------------------------------------------------------- admin
/// The owner clears a lockout (including the permanent one): user by id or username.
pub async fn admin_unlock(st: &AppState, user: String) -> ApiResult<Value> {
    let out = st
        .db
        .write(move |tx| {
            let id: Option<String> = tx
                .prepare_cached("SELECT id FROM users WHERE id=? OR username=?")?
                .query_row(params![user, user.trim().to_lowercase()], |r| r.get(0))
                .optional()?;
            let Some(id) = id else { return Ok(None) };
            let n = tx
                .prepare_cached(
                    "UPDATE vault_recovery SET fails=0, locked_until=NULL WHERE user_id=?",
                )?
                .execute([id])?;
            Ok(Some(n))
        })
        .await?;
    match out {
        None => Err(ApiError::coded(404, "not_found", "no such user")),
        Some(0) => Err(ApiError::coded(
            404,
            "no_recovery",
            "this user has no recovery package",
        )),
        Some(_) => Ok(json!({"ok": true})),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ladder() {
        assert_eq!(lock_seconds_for(4), Some(0));
        assert_eq!(lock_seconds_for(5), Some(60));
        assert_eq!(lock_seconds_for(6), Some(0));
        assert_eq!(lock_seconds_for(12), Some(86400));
        assert_eq!(lock_seconds_for(20), None);
        let now = time::now();
        assert!(lock_state(Some(PERMANENT_UNTIL), &now).permanent);
        let l = lock_state(Some(&time::iso(&time::plus_seconds(&now, 60))), &now);
        assert!(l.locked && l.retry_after == Some(60));
        assert!(!lock_state(Some("garbage"), &now).locked);
    }
}
