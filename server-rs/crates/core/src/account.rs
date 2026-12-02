//! Account deletion (SPEC 6b, Python `server/account.py`): ONE function used by three doors
//! (`POST /api/me/delete-account`, `POST /admin/users/{uid}/delete`, `POST /control/users/{uid}/delete`).
//!
//! Deleted: the users row, tokens, devices, the 9 sync tables, media rows + `media/<uid>/`, the vault (items, media rows,
//! meta, recovery) + `vault/<uid>/`, food_review answers, problem reports of the account's devices (then empty report
//! groups), the username in `invites.used_by`. The same rows are removed from every backup copy
//! (`backups/gymbuddy-*.db`, `<db>.bak-vNN`). Kept: products/photos/labels, label_corrections, food reference,
//! operators/control devices, logs. Immediate, no grace period, `PRAGMA secure_delete=ON` (freed pages zeroed).
use crate::db::{columns, table_exists};
use crate::error::ApiResult;
use crate::migrate::SYNC_TABLES;
use crate::state::AppState;
use crate::util::is_hex32;
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};

pub const CONFIRM_WORD: &str = "DELETE";
/// Password attempts per account per 15 minutes (also for local callers).
pub const USER_RATE: (usize, f64) = (5, 900.0);
/// Calls per client IP per hour (local-direct exempt).
pub const IP_RATE: (usize, f64) = (20, 3600.0);

fn has(c: &Connection, table: &str, col: &str) -> bool {
    if !table_exists(c, table).unwrap_or(false) {
        return false;
    }
    col.is_empty()
        || columns(c, table)
            .unwrap_or_default()
            .iter()
            .any(|x| x == col)
}

/// Delete every row of `uid` inside an open transaction (live database or an older backup: missing
/// tables/columns are skipped). -> {name: rows}.
pub fn scrub_rows(c: &Connection, uid: &str) -> rusqlite::Result<Map<String, Value>> {
    let mut out = Map::new();
    fn run(
        out: &mut Map<String, Value>,
        uid: &str,
        name: &str,
        sql: &str,
        c: &Connection,
    ) -> rusqlite::Result<()> {
        let n = c.execute(sql, [uid])? as i64;
        let cur = out.get(name).and_then(|v| v.as_i64()).unwrap_or(0);
        out.insert(name.to_string(), json!(cur + n));
        Ok(())
    }
    for t in SYNC_TABLES {
        if has(c, t, "user_id") {
            run(
                &mut out,
                uid,
                t,
                &format!("DELETE FROM {t} WHERE user_id=?"),
                c,
            )?;
        }
    }
    for t in [
        "media",
        "vault_items",
        "vault_media",
        "vault_recovery",
        "vault_meta",
        "food_review",
    ] {
        if has(c, t, "user_id") {
            run(
                &mut out,
                uid,
                t,
                &format!("DELETE FROM {t} WHERE user_id=?"),
                c,
            )?;
        }
    }
    let devs: Vec<String> = if has(c, "devices", "user_id") {
        let mut st = c.prepare("SELECT id FROM devices WHERE user_id=?")?;
        let v = st
            .query_map([uid], |r| r.get::<_, String>(0))?
            .collect::<Result<Vec<_>, _>>()?;
        v
    } else {
        vec![]
    };
    if has(c, "diag_reports", "device_id") {
        let mut keys = devs;
        keys.push(format!("user:{uid}"));
        let mut n = 0i64;
        for part in keys.chunks(500) {
            let q = format!(
                "DELETE FROM diag_reports WHERE device_id IN ({})",
                vec!["?"; part.len()].join(",")
            );
            n += c.execute(&q, rusqlite::params_from_iter(part.iter()))? as i64;
        }
        out.insert("problem_reports".into(), json!(n));
        if has(c, "diag_groups", "fingerprint") {
            c.execute("DELETE FROM diag_groups WHERE fingerprint NOT IN (SELECT DISTINCT fingerprint FROM diag_reports)", [])?;
        }
    }
    if has(c, "devices", "user_id") {
        run(
            &mut out,
            uid,
            "devices",
            "DELETE FROM devices WHERE user_id=?",
            c,
        )?;
    }
    if has(c, "auth_tokens", "user_id") {
        run(
            &mut out,
            uid,
            "sessions",
            "DELETE FROM auth_tokens WHERE user_id=?",
            c,
        )?;
    }
    if has(c, "users", "id") {
        let u: Option<String> = c
            .query_row("SELECT username FROM users WHERE id=?", [uid], |r| r.get(0))
            .optional()?;
        if let Some(name) = u {
            if has(c, "invites", "used_by") {
                c.execute("UPDATE invites SET used_by=NULL WHERE used_by=?", [&name])?;
            }
        }
        run(&mut out, uid, "account", "DELETE FROM users WHERE id=?", c)?;
    }
    Ok(out)
}

fn count_files(d: &Path) -> u64 {
    let mut n = 0;
    let mut stack = vec![d.to_path_buf()];
    while let Some(x) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&x) else {
            continue;
        };
        for e in rd.flatten() {
            match e.file_type() {
                Ok(t) if t.is_dir() => stack.push(e.path()),
                Ok(_) => n += 1,
                Err(_) => {}
            }
        }
    }
    n
}

fn remove_dir(d: &Path) -> bool {
    if !d.exists() {
        return true;
    }
    let _ = std::fs::remove_dir_all(d);
    !d.exists()
}

fn pending_path(data: &Path) -> PathBuf {
    data.join("pending_deletes.json")
}

fn pending_read(data: &Path) -> Vec<String> {
    crate::util::read_json_object(&pending_path(data))
        .and_then(|m| m.get("users").cloned())
        .and_then(|v| v.as_array().cloned())
        .map(|a| {
            a.into_iter()
                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                .filter(|s| is_hex32(s))
                .collect()
        })
        .unwrap_or_default()
}

fn pending_write(data: &Path, users: &[String]) {
    let p = pending_path(data);
    if users.is_empty() {
        let _ = std::fs::remove_file(&p);
        return;
    }
    let mut u = users.to_vec();
    u.sort();
    u.dedup();
    let text = serde_json::to_string_pretty(&json!({ "users": u })).unwrap_or_default();
    let _ = crate::util::write_via_tmp(&p, text.as_bytes());
}

static PENDING_LOCK: parking_lot::Mutex<()> = parking_lot::const_mutex(());

/// Remove folders of deleted accounts that could not be removed earlier (start + after every deletion).
pub fn retry_pending(data: &Path) -> usize {
    let _g = PENDING_LOCK.lock();
    let left: Vec<String> = pending_read(data)
        .into_iter()
        .filter(|uid| {
            !["media", "vault"]
                .iter()
                .all(|b| remove_dir(&data.join(b).join(uid)))
        })
        .collect();
    pending_write(data, &left);
    left.len()
}

fn remove_user_files(data: &Path, uid: &str) -> Value {
    let mut res = Map::new();
    let mut left = false;
    for key in ["media", "vault"] {
        let d = data.join(key).join(uid);
        let before = count_files(&d);
        if !remove_dir(&d) {
            left = true;
        }
        res.insert(key.into(), json!(before - count_files(&d).min(before)));
    }
    if left {
        let _g = PENDING_LOCK.lock();
        let mut cur = pending_read(data);
        if !cur.iter().any(|x| x == uid) {
            cur.push(uid.to_string());
            pending_write(data, &cur);
        }
    }
    Value::Object(res)
}

/// Every SQLite copy the server keeps: `<data>/backups/gymbuddy-*.db` and `<db>.bak-v*`.
pub fn backup_files(data: &Path, db_path: &Path) -> Vec<PathBuf> {
    let mut a: Vec<PathBuf> = std::fs::read_dir(data.join("backups"))
        .map(|rd| {
            rd.flatten()
                .map(|e| e.path())
                .filter(|p| {
                    p.file_name()
                        .and_then(|n| n.to_str())
                        .map(|n| n.starts_with("gymbuddy-") && n.ends_with(".db"))
                        .unwrap_or(false)
                })
                .collect()
        })
        .unwrap_or_default();
    a.sort();
    let name = db_path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("gymbuddy.db")
        .to_string();
    let mut b: Vec<PathBuf> = db_path
        .parent()
        .and_then(|d| std::fs::read_dir(d).ok())
        .map(|rd| {
            rd.flatten()
                .map(|e| e.path())
                .filter(|p| {
                    p.file_name()
                        .and_then(|n| n.to_str())
                        .map(|n| n.starts_with(&format!("{name}.bak-v")))
                        .unwrap_or(false)
                })
                .collect()
        })
        .unwrap_or_default();
    b.sort();
    a.extend(b);
    a.into_iter().filter(|p| p.is_file()).collect()
}

fn scrub_backups(data: &Path, db_path: &Path, uid: &str) -> Value {
    let (mut checked, mut cleaned, mut failed) = (0, 0, 0);
    for f in backup_files(data, db_path) {
        checked += 1;
        let r = (|| -> rusqlite::Result<i64> {
            let mut c =
                Connection::open_with_flags(&f, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
            c.busy_timeout(std::time::Duration::from_secs(5))?;
            c.execute_batch("PRAGMA secure_delete=ON")?;
            let tx = c.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let n: i64 = scrub_rows(&tx, uid)?
                .values()
                .filter_map(|v| v.as_i64())
                .sum();
            tx.commit()?;
            Ok(n)
        })();
        match r {
            Ok(n) if n > 0 => cleaned += 1,
            Ok(_) => {}
            Err(_) => failed += 1,
        }
    }
    json!({"checked": checked, "cleaned": cleaned, "failed": failed})
}

/// Delete the account `uid` and everything tied to it. `Ok(None)` when no such account exists.
/// -> `{"ok":true,"deleted":{..},"files":{"media","vault"},"backups":{"checked","cleaned","failed"}}`
pub async fn delete_account(st: &AppState, uid: &str, by: &str) -> ApiResult<Option<Value>> {
    if !is_hex32(uid) {
        return Ok(None);
    }
    let u = uid.to_string();
    let res = st
        .db
        .write(move |tx| {
            tx.execute_batch("PRAGMA secure_delete=ON")?;
            let name: Option<String> = tx
                .query_row("SELECT username FROM users WHERE id=?", [&u], |r| r.get(0))
                .optional()?;
            let Some(name) = name else {
                tx.execute_batch("PRAGMA secure_delete=OFF")?;
                return Ok(None);
            };
            let deleted = scrub_rows(tx, &u)?;
            let left: i64 = tx.query_row("SELECT COUNT(*) FROM users", [], |r| r.get(0))?;
            tx.execute_batch("PRAGMA secure_delete=OFF")?;
            Ok(Some((name, deleted, left == 0)))
        })
        .await?;
    let Some((username, deleted, empty)) = res else {
        return Ok(None);
    };
    if empty {
        let mut m = Map::new();
        m.insert("accounts_existed".into(), json!(true));
        st.update_settings(m)?;
    }
    let (data, dbp, u) = (st.cfg.data.clone(), st.cfg.db_path.clone(), uid.to_string());
    let (files, backups) = tokio::task::spawn_blocking(move || {
        let files = remove_user_files(&data, &u);
        let backups = scrub_backups(&data, &dbp, &u);
        retry_pending(&data);
        (files, backups)
    })
    .await?;
    st.clients.forget_user(&username);
    let rows: i64 = deleted.values().filter_map(|v| v.as_i64()).sum();
    let nfiles = files["media"].as_i64().unwrap_or(0) + files["vault"].as_i64().unwrap_or(0);
    let mut msg = format!(
        "account deleted by the {by}: {rows} rows, {nfiles} files, {} backups cleaned",
        backups["cleaned"].as_i64().unwrap_or(0)
    );
    let failed = backups["failed"].as_i64().unwrap_or(0);
    if failed > 0 {
        msg.push_str(&format!(", {failed} backups could not be cleaned"));
    }
    st.logbook
        .emit_full("INFO", "admin", &msg, true, Map::new());
    Ok(Some(
        json!({"ok": true, "deleted": deleted, "files": files, "backups": backups}),
    ))
}
