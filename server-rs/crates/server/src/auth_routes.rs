//! `/api/auth/*` (SPEC 4): register (registration policy + invites), login (brakes), me, logout.
use axum::extract::State;
use axum::http::HeaderMap;
use axum::routing::{get, post};
use axum::{Json, Router};
use gb_core::auth::{self, rate_limit, AuthUser};
use gb_core::error::{ApiError, ApiResult};
use gb_core::extract::JsonBody;
use gb_core::invites::{consume_invite, norm_invite};
use gb_core::migrate::SYNC_TABLES;
use gb_core::net::ReqInfo;
use gb_core::state::AppState;
use gb_core::time::now_iso;
use gb_core::util;
use rusqlite::{params, OptionalExtension};
use serde::Deserialize;
use serde_json::{json, Value};

const INVITE_FAIL_GLOBAL: (usize, f64) = (100, 3600.0);

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/api/auth/register", post(register))
        .route("/api/auth/login", post(login))
        .route("/api/auth/me", get(me))
        .route("/api/auth/logout", post(logout))
        .route("/api/me/delete-account", post(delete_account))
}

#[derive(Deserialize)]
struct Credentials {
    username: String,
    password: String,
    #[serde(default)]
    device_name: Option<String>,
}

#[derive(Deserialize)]
struct RegisterBody {
    username: String,
    password: String,
    #[serde(default)]
    device_name: Option<String>,
    #[serde(default)]
    invite_code: Option<String>,
}

fn valid_username(n: &str) -> bool {
    (3..=32).contains(&n.len())
        && n.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'.')
}

fn device_name_of(body: Option<&str>, headers: &HeaderMap) -> Option<String> {
    match body {
        Some(s) if !s.is_empty() => Some(s.to_string()),
        _ => headers
            .get("x-gymbuddy-device-name")
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string()),
    }
}

async fn register(
    State(st): State<AppState>,
    info: ReqInfo,
    headers: HeaderMap,
    JsonBody(cred): JsonBody<RegisterBody>,
) -> ApiResult<Json<Value>> {
    rate_limit(&st, &info, "register")?;
    let name = cred.username.trim().to_lowercase();
    if !valid_username(&name) {
        return Err(ApiError::detail(
            400,
            "username must be 3-32 chars of a-z 0-9 _ .",
        ));
    }
    let n = cred.password.chars().count();
    if !(6..=256).contains(&n) {
        return Err(ApiError::detail(400, "password must be 6-256 characters"));
    }
    let proxied = info.proxied;
    let mode = st.registration_mode(proxied);
    let code = norm_invite(cred.invite_code.as_deref());
    // the last account was deleted (6b): from then on the mode decides even on an empty server
    let had_accounts = st
        .read_settings()
        .get("accounts_existed")
        .map(gb_core::settings::truthy)
        .unwrap_or(false);
    let users_exist = had_accounts
        || st
            .db
            .read(|c| {
                Ok(c.prepare_cached("SELECT 1 FROM users LIMIT 1")?
                    .query_row([], |_| Ok(()))
                    .optional()?
                    .is_some())
            })
            .await?;
    if users_exist && mode == "closed" {
        return Err(ApiError::coded(
            403,
            "registration_closed",
            "registration is closed on this server",
        ));
    }
    if users_exist && mode == "invite" && code.is_empty() {
        return Err(ApiError::coded(
            403,
            "invite_required",
            "an invite code is required to create an account",
        ));
    }
    let pw = auth::hash_pw_async(cred.password.clone()).await;
    let dev_name = device_name_of(cred.device_name.as_deref(), &headers);
    let dev_name2 = dev_name.clone();
    let st2 = st.clone();
    let name2 = name.clone();
    let mode_now = st.registration_mode(proxied);
    let (uid, tok, did) = st
        .db
        .write(move |c| {
            let count: i64 = c
                .prepare_cached("SELECT COUNT(*) FROM users")?
                .query_row([], |r| r.get(0))?;
            let first = count == 0;
            if !first || had_accounts {
                let gate = if mode_now == "closed" {
                    Err(ApiError::coded(
                        403,
                        "registration_closed",
                        "registration is closed on this server",
                    ))
                } else if mode_now == "invite" {
                    if code.is_empty() {
                        Err(ApiError::coded(
                            403,
                            "invite_required",
                            "an invite code is required to create an account",
                        ))
                    } else if !consume_invite(c, &code, &name2)? {
                        Err(ApiError::coded(
                            403,
                            "invite_invalid",
                            "that invite code is not valid",
                        ))
                    } else {
                        Ok(())
                    }
                } else {
                    Ok(())
                };
                if let Err(e) = gate {
                    if e.code() == Some("invite_invalid") {
                        let wait = st2.limiter.hit(
                            "invite_fail",
                            INVITE_FAIL_GLOBAL.0,
                            INVITE_FAIL_GLOBAL.1,
                        );
                        if wait > 0 {
                            return Err(ApiError::coded(
                                429,
                                "too_many_attempts",
                                "too many wrong invite codes, try again later",
                            )
                            .with_header("retry-after", wait.to_string()));
                        }
                    }
                    return Err(e);
                }
            }
            if c.prepare_cached("SELECT 1 FROM users WHERE username=?")?
                .query_row([&name2], |_| Ok(()))
                .optional()?
                .is_some()
            {
                return Err(ApiError::detail(409, "username already taken"));
            }
            let uid = util::token_hex(16);
            c.prepare_cached("INSERT INTO users(id,username,pw_hash,created_at) VALUES(?,?,?,?)")?
                .execute(params![uid, name2, pw, now_iso()])?;
            if first && !proxied {
                for t in SYNC_TABLES {
                    c.execute(
                        &format!("UPDATE {t} SET user_id=? WHERE user_id IS NULL OR user_id=''"),
                        [&uid],
                    )?;
                }
            }
            let (tok, did) = auth::issue_token_device(c, &uid, dev_name2.as_deref())?;
            Ok((uid, tok, did))
        })
        .await?;
    Ok(Json(
        json!({"token": tok, "user": {"id": uid, "username": name},
                   "device": {"id": did, "name": auth::clean_device_name(dev_name.as_deref())}}),
    ))
}

async fn login(
    State(st): State<AppState>,
    info: ReqInfo,
    headers: HeaderMap,
    JsonBody(cred): JsonBody<Credentials>,
) -> ApiResult<Json<Value>> {
    rate_limit(&st, &info, "login")?;
    let name = cred.username.trim().to_lowercase();
    let key = format!("loginfail|{}|{}", name, info.client_ip);
    if st.limiter.count(&key, 60.0) >= 5 {
        return Err(
            ApiError::detail(429, "too many failed logins, try again in a minute")
                .with_header("retry-after", "60"),
        );
    }
    let name2 = name.clone();
    let u = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached(
                "SELECT id, username, pw_hash, disabled FROM users WHERE username=?",
            )?
            .query_row([name2], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, Option<i64>>(3)?.unwrap_or(0),
                ))
            })
            .optional()?)
        })
        .await?;
    let pw: String = cred.password.chars().take(256).collect();
    let stored = u
        .as_ref()
        .map(|x| x.2.clone())
        .unwrap_or_else(|| auth::dummy_hash().to_string());
    let good = auth::check_pw_async(pw, stored).await;
    let Some((uid, uname, _, disabled)) = u.filter(|_| good) else {
        st.limiter.record(&key, 60.0);
        return Err(ApiError::detail(401, "invalid username or password"));
    };
    if disabled != 0 {
        return Err(ApiError::detail(
            403,
            "this account has been disabled by the server owner",
        ));
    }
    let dev_name = device_name_of(cred.device_name.as_deref(), &headers);
    let dev_name2 = dev_name.clone();
    let uid2 = uid.clone();
    let (tok, did) = st
        .db
        .write(move |c| auth::issue_token_device(c, &uid2, dev_name2.as_deref()))
        .await?;
    st.limiter.remove(&key);
    Ok(Json(
        json!({"token": tok, "user": {"id": uid, "username": uname},
                   "device": {"id": did, "name": auth::clean_device_name(dev_name.as_deref())}}),
    ))
}

async fn me(user: AuthUser) -> Json<Value> {
    Json(json!({"id": user.id, "username": user.username}))
}

async fn logout(State(st): State<AppState>, user: AuthUser) -> ApiResult<Json<Value>> {
    let (th, did) = (user.token_hash.clone(), user.device_id.clone());
    st.db
        .write(move |c| {
            c.prepare_cached("DELETE FROM auth_tokens WHERE token_hash=?")?
                .execute([&th])?;
            if !did.is_empty() {
                c.prepare_cached("DELETE FROM devices WHERE id=?")?
                    .execute([&did])?;
            }
            Ok(())
        })
        .await?;
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
struct DeleteAccountBody {
    password: String,
    confirm: String,
}

/// "Delete my account" (SPEC 6/6b): token only (no 426), typed DELETE, per-IP + per-account limits, password.
async fn delete_account(
    State(st): State<AppState>,
    info: ReqInfo,
    user: AuthUser,
    JsonBody(body): JsonBody<DeleteAccountBody>,
) -> ApiResult<Json<Value>> {
    use gb_core::account;
    if body.confirm != account::CONFIRM_WORD {
        return Err(ApiError::coded(
            400,
            "confirm_required",
            "type DELETE to confirm",
        ));
    }
    if !info.local_direct() {
        let wait = st.limiter.hit(
            &format!("account_delete|{}", info.client_ip),
            account::IP_RATE.0,
            account::IP_RATE.1,
        );
        if wait > 0 {
            return Err(ApiError::too_many(wait));
        }
    }
    let wait = st.limiter.hit(
        &format!("account_delete_user|{}", user.id),
        account::USER_RATE.0,
        account::USER_RATE.1,
    );
    if wait > 0 {
        return Err(
            ApiError::coded(429, "rate_limited", "too many attempts, try again later")
                .with_header("retry-after", wait.to_string()),
        );
    }
    let uid = user.id.clone();
    let stored: Option<String> = st
        .db
        .read(move |c| {
            Ok(c.prepare_cached("SELECT pw_hash FROM users WHERE id=?")?
                .query_row([uid], |r| r.get(0))
                .optional()?)
        })
        .await?;
    let pw: String = body.password.chars().take(256).collect();
    let good = match stored {
        Some(h) => auth::check_pw_async(pw, h).await,
        None => false,
    };
    if !good {
        return Err(ApiError::coded(
            403,
            "wrong_password",
            "that password is not correct",
        ));
    }
    match account::delete_account(&st, &user.id, "account holder").await? {
        Some(v) => Ok(Json(v)),
        None => Err(ApiError::unauthorized()), // deleted by a parallel call a moment ago
    }
}
