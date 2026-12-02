//! The /admin side of the control layer (control.py `make_admin_router`): remote-control settings, operators,
//! pairing codes, panels (control devices) approve/revoke, audit. Loopback admin only (the middleware's rule).
use crate::control::{self, LEVELS};
use gb_core::prelude::*;
use gb_core::time;

fn emit(st: &AppState, msg: &str) {
    st.logbook.emit("INFO", "admin", msg);
}

// ------------------------------------------------------------------------------------------------ settings
pub fn remote_enabled(st: &AppState) -> bool {
    st.read_settings().get("remote_control_enabled") == Some(&Value::Bool(true))
}

pub fn lan_http_allowed(st: &AppState) -> bool {
    st.read_settings().get("allow_lan_http") != Some(&Value::Bool(false))
}

fn settings_view(st: &AppState) -> Value {
    json!({"remote_control_enabled": remote_enabled(st), "allow_lan_http": lan_http_allowed(st)})
}

#[derive(Deserialize)]
struct SettingsBody {
    #[serde(default, deserialize_with = "opt_lax_bool")]
    remote_control_enabled: Option<bool>,
    #[serde(default, deserialize_with = "opt_lax_bool")]
    allow_lan_http: Option<bool>,
}

async fn settings_get(State(st): State<AppState>) -> Json<Value> {
    Json(settings_view(&st))
}

async fn settings_set(
    State(st): State<AppState>,
    JsonBody(b): JsonBody<SettingsBody>,
) -> ApiResult<Json<Value>> {
    let mut patch = Map::new();
    let mut parts = Vec::new();
    for (k, v) in [
        ("remote_control_enabled", b.remote_control_enabled),
        ("allow_lan_http", b.allow_lan_http),
    ] {
        if let Some(v) = v {
            patch.insert(k.into(), json!(v));
            parts.push(format!("{k}={}", if v { "True" } else { "False" }));
        }
    }
    if !patch.is_empty() {
        st.update_settings(patch)?;
        emit(
            &st,
            &format!("control settings changed: {}", parts.join(", ")),
        );
    }
    Ok(Json(settings_view(&st)))
}

// ------------------------------------------------------------------------------------------------ operators
fn op_view(r: &rusqlite::Row<'_>) -> rusqlite::Result<Value> {
    Ok(
        json!({"id": r.v("id")?, "name": r.v("name")?, "created_at": r.v("created_at")?, "disabled": r.b("disabled")?,
              "failed_count": r.v("failed_count")?, "locked_until": r.v("locked_until")?}),
    )
}

pub fn norm_operator(name: &str) -> String {
    name.trim().to_lowercase()
}

fn operator_name_ok(n: &str) -> bool {
    let len = n.chars().count();
    (3..=32).contains(&len)
        && n.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"_.-".contains(&b))
}

fn password_problem(pw: &str) -> Option<String> {
    let n = pw.chars().count();
    if n < 10 {
        return Some("password must be at least 10 characters".into());
    }
    if n > 256 {
        return Some("password must be at most 256 characters".into());
    }
    let distinct: std::collections::HashSet<char> = pw.chars().collect();
    if distinct.len() < 4 {
        return Some("password is too repetitive".into());
    }
    None
}

#[derive(Deserialize)]
struct OperatorBody {
    name: String,
    password: String,
}

async fn operators_list(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    let rows = st
        .db
        .read(|c| {
            let mut q = c.prepare_cached("SELECT * FROM operators ORDER BY created_at, name")?;
            let rows = q.query_map([], op_view)?;
            Ok(rows.collect::<Result<Vec<_>, _>>()?)
        })
        .await?;
    Ok(Json(Value::Array(rows)))
}

async fn operators_add(
    State(st): State<AppState>,
    JsonBody(b): JsonBody<OperatorBody>,
) -> ApiResult<Json<Value>> {
    let name = norm_operator(&b.name);
    if !operator_name_ok(&name) {
        return Err(ApiError::detail(
            400,
            "operator name must be 3-32 characters: a-z 0-9 . _ -",
        ));
    }
    if let Some(p) = password_problem(&b.password) {
        return Err(ApiError::detail(400, p));
    }
    let pw = control::hash_password_async(b.password).await; // slow: before the write lock
    let n2 = name.clone();
    let v = st
        .db
        .write(move |c| {
            if c.prepare_cached("SELECT 1 FROM operators WHERE name=?")?
                .query_row([&n2], |_| Ok(()))
                .optional()?
                .is_some()
            {
                return Err(ApiError::detail(
                    400,
                    "an operator with that name already exists",
                ));
            }
            c.prepare_cached("INSERT INTO operators(id,name,pw_hash,created_at) VALUES(?,?,?,?)")?
                .execute(params![util::token_hex(8), n2, pw, now_iso()])?;
            Ok(c.prepare_cached("SELECT * FROM operators WHERE name=?")?
                .query_row([&n2], op_view)?)
        })
        .await?;
    emit(&st, &format!("operator created: {name}"));
    Ok(Json(v))
}

#[derive(Deserialize)]
struct DisabledFlag {
    #[serde(deserialize_with = "lax_bool")]
    disabled: bool,
}

async fn operators_disabled(
    State(st): State<AppState>,
    Path(name): Path<String>,
    JsonBody(b): JsonBody<DisabledFlag>,
) -> ApiResult<Json<Value>> {
    let name = norm_operator(&name);
    let d = b.disabled;
    let (v, n) = st
        .db
        .write(move |c| {
            let id: Option<String> = c
                .prepare_cached("SELECT id FROM operators WHERE name=?")?
                .query_row([&name], |r| r.get(0))
                .optional()?;
            let Some(id) = id else {
                return Err(ApiError::detail(404, "no such operator"));
            };
            c.prepare_cached("UPDATE operators SET disabled=? WHERE id=?")?
                .execute(params![d as i64, id])?;
            let v = c
                .prepare_cached("SELECT * FROM operators WHERE id=?")?
                .query_row([&id], op_view)?;
            Ok((v, name))
        })
        .await?;
    emit(
        &st,
        &format!("operator {n} {}", if d { "disabled" } else { "enabled" }),
    );
    Ok(Json(v))
}

// ------------------------------------------------------------------------------------------------ pairing
async fn pairing_create(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    let now = time::now();
    let code = util::random_code(control::PAIR_ALPHABET, control::PAIR_LEN);
    let h = control::code_hash(&code);
    let (cutoff_codes, cutoff_pending) = (
        time::iso(&(now - chrono::Duration::days(1))),
        time::iso(&(now - chrono::Duration::seconds(control::PENDING_TTL_S))),
    );
    let (now_s, exp_s) = (
        time::iso(&now),
        time::iso(&(now + chrono::Duration::seconds(control::PAIR_TTL_S))),
    );
    let (n2, e2) = (now_s.clone(), exp_s.clone());
    st.db
        .write(move |c| {
            c.prepare_cached("DELETE FROM control_pairings WHERE expires_at < ?")?.execute([&cutoff_codes])?;
            c.prepare_cached("DELETE FROM control_devices WHERE status='pending' AND created_at < ?")?.execute([&cutoff_pending])?;
            let active: i64 = c
                .prepare_cached("SELECT COUNT(*) FROM control_pairings WHERE used_at IS NULL AND expires_at > ?")?
                .query_row([&n2], |r| r.get(0))?;
            if active >= control::PAIR_MAX_ACTIVE {
                return Err(ApiError::detail(429, "too many open pairing codes; wait for them to expire"));
            }
            c.prepare_cached("INSERT INTO control_pairings(code_hash,created_at,expires_at) VALUES(?,?,?)")?
                .execute(params![h, n2, e2])?;
            Ok(())
        })
        .await?;
    let addrs: Vec<Value> = st
        .addresses(true)
        .into_iter()
        .filter_map(|a| a.get("url").cloned())
        .collect();
    let payload = json!({"v": 1, "addresses": addrs, "code": code});
    emit(
        &st,
        &format!("pairing code created (valid {} s)", control::PAIR_TTL_S),
    ); // never the code
    Ok(Json(json!({
        "code": format!("{}-{}", &code[..5], &code[5..]), "expires_in_s": control::PAIR_TTL_S, "expires_at": exp_s,
        "addresses": addrs, "qr_payload": serde_json::to_string(&payload).unwrap_or_default(),
    })))
}

// ------------------------------------------------------------------------------------------------ panels
const DEV_SELECT: &str =
    "SELECT d.*, o.name AS operator FROM control_devices d JOIN operators o ON o.id=d.operator_id";

fn dev_view(r: &rusqlite::Row<'_>) -> rusqlite::Result<Value> {
    let claimed = r.os("claimed_at")?.map(|s| !s.is_empty()).unwrap_or(false);
    Ok(
        json!({"id": r.v("id")?, "name": r.v("name")?, "operator": r.v("operator")?, "status": r.v("status")?,
              "level": r.v("level")?, "requested_level": r.v("requested_level")?, "created_at": r.v("created_at")?,
              "approved_at": r.v("approved_at")?, "claimed": claimed, "last_seen_at": r.v("last_seen_at")?,
              "revoked_at": r.v("revoked_at")?}),
    )
}

/// The device by id or unique id prefix (>= 4 chars). (id, status, requested_level)
fn find_device(c: &rusqlite::Connection, rf: &str) -> ApiResult<(String, String, String)> {
    let rf = rf.trim().to_lowercase();
    let prefix_arg = if rf.chars().count() >= 4 {
        rf.clone()
    } else {
        String::new()
    };
    let like: String = rf
        .chars()
        .filter(|ch| !matches!(ch, '%' | '_' | '\\'))
        .collect::<String>()
        + "%";
    let sql = format!("{DEV_SELECT} WHERE d.id=? OR (? != '' AND d.id LIKE ? ESCAPE '\\')");
    let mut q = c.prepare_cached(&sql)?;
    let rows: Vec<(String, String, String)> = q
        .query_map(params![rf, prefix_arg, like], |r| {
            Ok((r.s("id")?, r.s("status")?, r.s("requested_level")?))
        })?
        .collect::<Result<Vec<_>, _>>()?;
    let exact: Vec<_> = rows.iter().filter(|r| r.0 == rf).cloned().collect();
    let rows = if exact.is_empty() { rows } else { exact };
    match rows.len() {
        0 => Err(ApiError::detail(404, "no such device")),
        1 => Ok(rows.into_iter().next().expect("one row")),
        _ => Err(ApiError::detail(
            400,
            "that id matches more than one device; type more of it",
        )),
    }
}

async fn panels_list(State(st): State<AppState>) -> ApiResult<Json<Value>> {
    let rows = st
        .db
        .read(|c| {
            let mut q = c.prepare_cached(&format!("{DEV_SELECT} ORDER BY d.created_at DESC"))?;
            let rows = q.query_map([], dev_view)?;
            Ok(rows.collect::<Result<Vec<_>, _>>()?)
        })
        .await?;
    Ok(Json(Value::Array(rows)))
}

#[derive(Deserialize)]
struct ApproveBody {
    #[serde(default)]
    level: Option<String>,
}

async fn panels_approve(
    State(st): State<AppState>,
    Path(rf): Path<String>,
    OptJsonBody(b): OptJsonBody<ApproveBody>,
) -> ApiResult<Json<Value>> {
    let level = b.and_then(|b| b.level);
    if let Some(l) = &level {
        if !LEVELS.contains(&l.to_lowercase().as_str()) {
            return Err(ApiError::detail(
                400,
                "level must be watch, control or full",
            ));
        }
    }
    let (v, id, lv) = st
        .db
        .write(move |c| {
            let (id, status, requested) = find_device(c, &rf)?;
            if status != "pending" {
                return Err(ApiError::detail(
                    400,
                    format!("that device is {status}, not pending"),
                ));
            }
            let lv = level.unwrap_or(requested).to_lowercase();
            c.prepare_cached(
                "UPDATE control_devices SET status='approved', level=?, approved_at=? WHERE id=?",
            )?
            .execute(params![lv, now_iso(), id])?;
            let v = c
                .prepare_cached(&format!("{DEV_SELECT} WHERE d.id=?"))?
                .query_row([&id], dev_view)?;
            Ok((v, id, lv))
        })
        .await?;
    emit(&st, &format!("device {id} approved at level {lv}"));
    Ok(Json(v))
}

async fn panels_revoke(
    State(st): State<AppState>,
    Path(rf): Path<String>,
) -> ApiResult<Json<Value>> {
    let (v, id) = st
        .db
        .write(move |c| {
            let (id, status, _) = find_device(c, &rf)?;
            if status != "revoked" {
                c.prepare_cached(
                    "UPDATE control_devices SET status='revoked', revoked_at=? WHERE id=?",
                )?
                .execute(params![now_iso(), id])?;
            }
            let v = c
                .prepare_cached(&format!("{DEV_SELECT} WHERE d.id=?"))?
                .query_row([&id], dev_view)?;
            Ok((v, id))
        })
        .await?;
    emit(&st, &format!("device {id} revoked"));
    Ok(Json(v))
}

#[derive(Deserialize)]
pub struct AuditQ {
    pub n: Option<i64>,
}

async fn audit_get(State(st): State<AppState>, Q(q): Q<AuditQ>) -> ApiResult<Json<Value>> {
    Ok(Json(control::audit_list(&st, q.n.unwrap_or(100)).await?))
}

pub fn router() -> Router<AppState> {
    Router::new()
        .route(
            "/admin/control/settings",
            get(settings_get).post(settings_set),
        )
        .route("/admin/operators", get(operators_list).post(operators_add))
        .route("/admin/operators/:name/disabled", post(operators_disabled))
        .route("/admin/control/pairing", post(pairing_create))
        .route("/admin/control/panels", get(panels_list))
        .route("/admin/control/panels/:ref/approve", post(panels_approve))
        .route("/admin/control/panels/:ref/revoke", post(panels_revoke))
        .route("/admin/control/audit", get(audit_get))
}
