//! Invite codes (SPEC 4): 8 chars of `ABCDEFGHJKMNPQRSTUVWXYZ23456789`, stored as
//! `sha256("gymbuddy-invite:"+CODE)`, single use, atomic.
use crate::error::ApiResult;
use crate::time::now_iso;
use crate::util;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

pub const INVITE_ALPHABET: &str = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
pub const INVITE_LEN: usize = 8;

/// Spaces/dashes dropped, upper-cased.
pub fn norm_invite(code: Option<&str>) -> String {
    code.unwrap_or("")
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .collect::<String>()
        .to_uppercase()
}

pub fn invite_hash(code: &str) -> String {
    util::sha256_hex(format!("gymbuddy-invite:{code}"))
}

fn status_of(
    revoked: &Option<String>,
    used: &Option<String>,
    expires: &Option<String>,
) -> &'static str {
    if revoked.as_deref().map(|s| !s.is_empty()).unwrap_or(false) {
        "revoked"
    } else if used.as_deref().map(|s| !s.is_empty()).unwrap_or(false) {
        "used"
    } else if expires
        .as_deref()
        .map(|e| !e.is_empty() && e <= now_iso().as_str())
        .unwrap_or(false)
    {
        "expired"
    } else {
        "active"
    }
}

/// `{id,hint,label,created_at,expires_at,status,used_at,used_by,revoked_at}` of a row of `invites`.
pub fn invite_view(r: &rusqlite::Row<'_>) -> rusqlite::Result<Value> {
    let revoked: Option<String> = r.get("revoked_at")?;
    let used: Option<String> = r.get("used_at")?;
    let expires: Option<String> = r.get("expires_at")?;
    Ok(json!({
        "id": r.get::<_, String>("id")?, "hint": r.get::<_, String>("hint")?, "label": r.get::<_, String>("label")?,
        "created_at": r.get::<_, String>("created_at")?, "expires_at": expires,
        "status": status_of(&revoked, &used, &expires), "used_at": used,
        "used_by": r.get::<_, Option<String>>("used_by")?, "revoked_at": revoked,
    }))
}

/// Create one invite; the answer carries the plain `code` (shown ONLY here).
pub fn create_invite(c: &Connection, label: &str, expires_at: Option<&str>) -> ApiResult<Value> {
    let code = util::random_code(INVITE_ALPHABET, INVITE_LEN);
    let iid = util::token_hex(8);
    let hint = format!("{}{}", &code[..2], "*".repeat(INVITE_LEN - 2));
    c.prepare_cached(
        "INSERT INTO invites(id,code_hash,hint,label,created_at,expires_at) VALUES(?,?,?,?,?,?)",
    )?
    .execute(params![
        iid,
        invite_hash(&code),
        hint,
        label,
        now_iso(),
        expires_at
    ])?;
    let mut v = c
        .prepare_cached("SELECT * FROM invites WHERE id=?")?
        .query_row([&iid], invite_view)?;
    v["code"] = json!(code);
    Ok(v)
}

/// All invites, newest first (ties by id, as Python).
pub fn list_invites(c: &Connection) -> ApiResult<Vec<Value>> {
    let mut st = c.prepare_cached("SELECT * FROM invites ORDER BY created_at DESC, id")?;
    let rows = st.query_map([], invite_view)?;
    Ok(rows.collect::<Result<Vec<_>, _>>()?)
}

/// Number of active invites.
pub fn active_count(c: &Connection) -> ApiResult<i64> {
    Ok(list_invites(c)?
        .iter()
        .filter(|v| v["status"] == "active")
        .count() as i64)
}

/// Revoke (idempotent). Ok(false) when the id is unknown.
pub fn revoke_invite(c: &Connection, iid: &str) -> ApiResult<bool> {
    let exists = c
        .prepare_cached("SELECT 1 FROM invites WHERE id=?")?
        .query_row([iid], |_| Ok(()))
        .optional()?
        .is_some();
    if !exists {
        return Ok(false);
    }
    c.prepare_cached("UPDATE invites SET revoked_at=? WHERE id=? AND revoked_at IS NULL")?
        .execute(params![now_iso(), iid])?;
    Ok(true)
}

/// Python `admin.invites_revoke`: revoke (idempotent: the first revocation time is kept) and return the invite view.
/// Ok(None) when the id is unknown (the caller answers 404 `no such invite`).
pub fn revoke_invite_view(c: &Connection, iid: &str) -> ApiResult<Option<Value>> {
    if !revoke_invite(c, iid)? {
        return Ok(None);
    }
    Ok(c.prepare_cached("SELECT * FROM invites WHERE id=?")?
        .query_row([iid], invite_view)
        .optional()?)
}

/// Python label cleaning of `POST /admin/invites`: characters below U+0020 dropped, first 60 kept, then stripped.
pub fn clean_label(label: &str) -> String {
    let s: String = label.chars().filter(|ch| *ch >= ' ').take(60).collect();
    s.trim().to_string()
}

/// Single use, atomic: the UPDATE only matches an unused, unrevoked, unexpired code.
pub fn consume_invite(c: &Connection, code: &str, username: &str) -> ApiResult<bool> {
    if code.chars().count() != INVITE_LEN || code.chars().any(|ch| !INVITE_ALPHABET.contains(ch)) {
        return Ok(false);
    }
    let ts = now_iso();
    let n = c
        .prepare_cached(
            "UPDATE invites SET used_at=?, used_by=? WHERE code_hash=? AND used_at IS NULL \
             AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?)",
        )?
        .execute(params![ts, username, invite_hash(code), ts])?;
    Ok(n == 1)
}
