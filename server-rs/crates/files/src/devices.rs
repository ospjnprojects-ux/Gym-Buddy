//! Phone devices (SPEC 8 "Devices", Python vault.py): list + sign out for the phone, list + revoke for /admin,
//! plus the admin vault routes (stats numbers only, recovery unlock, purge).
use crate::common::vault_dir;
use gb_core::prelude::*;
use http::Uri;
use rusqlite::Connection;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/devices", get(devices))
        .route("/api/devices/:did", delete(sign_out))
}

pub fn admin_routes() -> Router<AppState> {
    Router::new()
        .route("/admin/devices", get(admin_devices))
        .route("/admin/devices/:did/revoke", post(admin_revoke))
        .route("/admin/vault/stats", get(admin_vault_stats))
        .route(
            "/admin/vault/:user_id/recovery/unlock",
            post(admin_recovery_unlock),
        )
        .route("/admin/vault/:user_id/purge", post(admin_vault_purge))
}

/// Live devices = not revoked and with an unexpired token (unless `include_revoked`). Newest activity first.
pub fn list_devices(
    c: &Connection,
    now: &str,
    uid: Option<&str>,
    include_revoked: bool,
    current: Option<&str>,
    admin: bool,
) -> ApiResult<Vec<Value>> {
    let mut q = String::from(
        "SELECT d.*, u.username FROM devices d JOIN users u ON u.id=d.user_id WHERE 1=1",
    );
    let mut a: Vec<String> = Vec::new();
    if let Some(u) = uid.filter(|u| !u.is_empty()) {
        q.push_str(" AND d.user_id=?");
        a.push(u.to_string());
    }
    if !include_revoked {
        q.push_str(
            " AND d.revoked_at IS NULL AND EXISTS (SELECT 1 FROM auth_tokens t WHERE t.device_id=d.id AND t.expires_at>=?)",
        );
        a.push(now.to_string());
    }
    q.push_str(" ORDER BY d.last_seen_at DESC");
    let mut st = c.prepare(&q)?;
    let mut rows = st.query(rusqlite::params_from_iter(a.iter()))?;
    let mut out = Vec::new();
    while let Some(r) = rows.next()? {
        let id = r.s("id")?;
        let mut d = Map::new();
        d.insert("id".into(), json!(id));
        d.insert("name".into(), r.v("name")?);
        d.insert("created_at".into(), r.v("created_at")?);
        d.insert("last_seen_at".into(), r.v("last_seen_at")?);
        d.insert("current".into(), json!(current == Some(id.as_str())));
        if admin {
            let revoked_at = r.os("revoked_at")?;
            d.insert("user_id".into(), r.v("user_id")?);
            d.insert("username".into(), r.v("username")?);
            d.insert("revoked".into(), json!(revoked_at.is_some()));
            d.insert("revoked_at".into(), json!(revoked_at));
        }
        out.push(Value::Object(d));
    }
    Ok(out)
}

async fn devices(State(st): State<AppState>, VaultUser(u): VaultUser) -> ApiResult<Json<Value>> {
    let (uid, did) = (u.id, u.device_id);
    let list = st
        .db
        .read(move |c| list_devices(c, &now_iso(), Some(&uid), false, Some(&did), false))
        .await?;
    Ok(Json(json!({ "devices": list })))
}

async fn sign_out(
    State(st): State<AppState>,
    VaultUser(u): VaultUser,
    Path(did): Path<String>,
) -> ApiResult<Json<Value>> {
    let uid = u.id;
    let found = st
        .db
        .write(move |tx| {
            let r: Option<String> = tx
                .prepare_cached("SELECT id FROM devices WHERE id=? AND user_id=?")?
                .query_row(params![did, uid], |r| r.get(0))
                .optional()?;
            if r.is_none() {
                return Ok(false);
            }
            tx.prepare_cached("UPDATE devices SET revoked_at=? WHERE id=? AND revoked_at IS NULL")?
                .execute(params![now_iso(), did])?;
            Ok(true)
        })
        .await?;
    if !found {
        return Err(ApiError::coded(404, "not_found", "no such device"));
    }
    Ok(Json(json!({"ok": true})))
}

// ------------------------------------------------------------------------------------------- admin
async fn admin_devices(State(st): State<AppState>, uri: Uri) -> ApiResult<Json<Value>> {
    let q = gb_core::extract::query_map(&uri);
    let include_revoked = match q.get("include_revoked") {
        None => false,
        Some(v) => {
            gb_core::extract::lax_bool_value(&Value::String(v.clone())).ok_or_else(|| {
                ApiError::validation(
                    vec![json!("query"), json!("include_revoked")],
                    "Input should be a valid boolean",
                    "bool_parsing",
                )
            })?
        }
    };
    let user = q.get("user").cloned().filter(|s| !s.is_empty());
    let out = st
        .db
        .read(move |c| {
            let mut uid = None;
            if let Some(user) = user {
                let r: Option<String> = c
                    .prepare_cached("SELECT id FROM users WHERE id=? OR username=?")?
                    .query_row(params![user, user.trim().to_lowercase()], |r| r.get(0))
                    .optional()?;
                match r {
                    Some(id) => uid = Some(id),
                    None => return Ok(None),
                }
            }
            Ok(Some(list_devices(
                c,
                &now_iso(),
                uid.as_deref(),
                include_revoked,
                None,
                true,
            )?))
        })
        .await?;
    match out {
        None => Err(ApiError::coded(404, "not_found", "no such user")),
        Some(list) => Ok(Json(json!({ "devices": list }))),
    }
}

async fn admin_revoke(
    State(st): State<AppState>,
    Path(did): Path<String>,
) -> ApiResult<Json<Value>> {
    let found = st
        .db
        .write(move |tx| {
            let r: Option<i64> = tx
                .prepare_cached("SELECT 1 FROM devices WHERE id=?")?
                .query_row([&did], |r| r.get(0))
                .optional()?;
            if r.is_none() {
                return Ok(false);
            }
            tx.prepare_cached("UPDATE devices SET revoked_at=? WHERE id=? AND revoked_at IS NULL")?
                .execute(params![now_iso(), did])?;
            Ok(true)
        })
        .await?;
    if !found {
        return Err(ApiError::coded(404, "not_found", "no such device"));
    }
    Ok(Json(json!({"ok": true})))
}

/// Counts and sizes per user. The server holds no key, so there is nothing else it could report.
async fn admin_vault_stats(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    let quota = st.cfg.vault_quota;
    let out = st
        .db
        .read(move |c| {
            let users: Vec<(String, Value)> = {
                let mut s =
                    c.prepare_cached("SELECT id, username FROM users ORDER BY created_at")?;
                let rows = s.query_map([], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?))
                })?;
                rows.map(|x| x.map(|(a, b)| (a, json!(b))))
                    .collect::<Result<_, _>>()?
            };
            let keys = ["items", "bytes", "media_bytes", "media_files"];
            let mut tot = [0i64; 4];
            let mut list = Vec::new();
            for (id, username) in users {
                let s = crate::vault::stats_for(c, &id)?;
                for (i, k) in keys.iter().enumerate() {
                    tot[i] += s.get(*k).and_then(|v| v.as_i64()).unwrap_or(0);
                }
                let nd: i64 = c
                    .prepare_cached(
                        "SELECT COUNT(*) FROM devices WHERE user_id=? AND revoked_at IS NULL",
                    )?
                    .query_row([&id], |r| r.get(0))?;
                let mut m = Map::new();
                m.insert("user_id".into(), json!(id));
                m.insert("username".into(), username);
                m.extend(s);
                m.insert("devices".into(), json!(nd));
                m.insert("recovery".into(), crate::recovery::summary(c, &id)?);
                list.push(Value::Object(m));
            }
            let total: Map<String, Value> = keys
                .iter()
                .zip(tot)
                .map(|(k, v)| (k.to_string(), json!(v)))
                .collect();
            Ok(json!({"users": list, "total": total, "quota": quota}))
        })
        .await?;
    Ok(Json(out))
}

async fn admin_recovery_unlock(
    State(st): State<AppState>,
    Path(user_id): Path<String>,
) -> ApiResult<Json<Value>> {
    Ok(Json(crate::recovery::admin_unlock(&st, user_id).await?))
}

#[derive(Deserialize)]
struct PurgeBody {
    #[serde(default)]
    confirm: String,
}

async fn admin_vault_purge(
    State(st): State<AppState>,
    Path(user_id): Path<String>,
    JsonBody(body): JsonBody<PurgeBody>,
) -> ApiResult<Json<Value>> {
    if body.confirm != "PURGE" {
        return Err(ApiError::coded(
            400,
            "confirm_required",
            "send {\"confirm\": \"PURGE\"}",
        ));
    }
    let vdir = vault_dir(&st);
    let out = st
        .db
        .write(move |tx| {
            let r: Option<i64> = tx
                .prepare_cached("SELECT 1 FROM users WHERE id=?")?
                .query_row([&user_id], |r| r.get(0))
                .optional()?;
            if r.is_none() {
                return Ok(None);
            }
            Ok(Some(crate::vault::purge_user(tx, &vdir, &user_id)?))
        })
        .await?;
    let Some(res) = out else {
        return Err(ApiError::coded(404, "not_found", "no such user"));
    };
    let mut m = Map::new();
    m.insert("ok".into(), json!(true));
    if let Value::Object(r) = res {
        m.extend(r);
    }
    Ok(Json(Value::Object(m)))
}
