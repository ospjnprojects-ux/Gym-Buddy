//! "Delete my synced data" (Python `media.purge` / `purge_preview`): notes, workouts, routines, gyms, day_marks,
//! food, machines, exercise_defs and every media row/file NOT referenced by a feedback voice note. Keeps users,
//! tokens, feedback (+ its voice media), products and the vault. No backup.
use crate::common::valid_media_id;
use gb_core::prelude::*;
use rusqlite::Connection;
use std::collections::HashSet;
use std::path::Path as FsPath;

pub const PURGE_TABLES: [&str; 8] = [
    "notes",
    "workouts",
    "routines",
    "gyms",
    "day_marks",
    "food",
    "machines",
    "exercise_defs",
];

/// `(" WHERE user_id IN (?,..)", args)`; None = every user (no filter).
fn where_of(uids: Option<&[String]>) -> (String, Vec<String>) {
    match uids {
        None => (String::new(), vec![]),
        Some(u) => {
            let ph = vec!["?"; u.len()].join(",");
            (format!(" WHERE user_id IN ({ph})"), u.to_vec())
        }
    }
}

/// {(user_id, media id)} referenced by feedback rows.
fn feedback_media(c: &Connection, uids: Option<&[String]>) -> ApiResult<HashSet<(String, String)>> {
    let (w, a) = where_of(uids);
    let mut st = c.prepare(&format!("SELECT user_id, voice FROM feedback{w}"))?;
    let mut rows = st.query(rusqlite::params_from_iter(a.iter()))?;
    let mut keep = HashSet::new();
    while let Some(r) = rows.next()? {
        let uid = r.s("user_id")?;
        let voice = r.os("voice")?;
        let Ok(Value::Array(refs)) = serde_json::from_str::<Value>(
            voice.as_deref().filter(|s| !s.is_empty()).unwrap_or("[]"),
        ) else {
            continue;
        };
        for x in refs {
            if let Some(id) = x.get("id").and_then(|v| v.as_str()) {
                if valid_media_id(id) {
                    keep.insert((uid.clone(), id.to_ascii_lowercase()));
                }
            }
        }
    }
    Ok(keep)
}

type Pairs = Vec<(String, String)>;

/// Media rows not referenced by feedback, plus the keep set.
fn media_victims(
    c: &Connection,
    uids: Option<&[String]>,
) -> ApiResult<(Pairs, HashSet<(String, String)>)> {
    let (w, a) = where_of(uids);
    let keep = feedback_media(c, uids)?;
    let mut st = c.prepare(&format!("SELECT user_id, id FROM media{w}"))?;
    let rows = st.query_map(rusqlite::params_from_iter(a.iter()), |r| {
        Ok((
            r.get::<_, Option<String>>(0)?.unwrap_or_default(),
            r.get::<_, Option<String>>(1)?.unwrap_or_default(),
        ))
    })?;
    let mut out = Vec::new();
    for x in rows {
        let x = x?;
        if !keep.contains(&x) {
            out.push(x);
        }
    }
    Ok((out, keep))
}

/// Files a purge removes: unreferenced files in the affected users' media folders (32-hex folders only).
fn victim_files(
    media: &FsPath,
    uids: Option<&[String]>,
    victims: &Pairs,
    keep: &HashSet<(String, String)>,
) -> Pairs {
    let mut dirs: HashSet<String> = victims.iter().map(|(u, _)| u.clone()).collect();
    match uids {
        Some(u) => dirs.extend(u.iter().cloned()),
        None => {
            if let Ok(rd) = std::fs::read_dir(media) {
                for e in rd.flatten() {
                    if e.path().is_dir() {
                        if let Some(n) = e.file_name().to_str() {
                            dirs.insert(n.to_string());
                        }
                    }
                }
            }
        }
    }
    let mut files = Vec::new();
    for u in dirs {
        if !util::is_hex32(&u) {
            continue;
        }
        let Ok(rd) = std::fs::read_dir(media.join(&u)) else {
            continue;
        };
        for e in rd.flatten() {
            if !e.path().is_file() {
                continue;
            }
            let Some(name) = e.file_name().to_str().map(|s| s.to_string()) else {
                continue;
            };
            let k = (u.clone(), name);
            if !keep.contains(&k) {
                files.push(k);
            }
        }
    }
    files
}

pub fn preview(c: &Connection, media: &FsPath, uids: Option<&[String]>) -> ApiResult<Value> {
    let (w, a) = where_of(uids);
    let mut counts = Map::new();
    for t in PURGE_TABLES {
        let n: i64 = c.query_row(
            &format!("SELECT COUNT(*) FROM {t}{w}"),
            rusqlite::params_from_iter(a.iter()),
            |r| r.get(0),
        )?;
        counts.insert(t.to_string(), json!(n));
    }
    let (victims, keep) = media_victims(c, uids)?;
    counts.insert("media".into(), json!(victims.len()));
    let files = victim_files(media, uids, &victims, &keep);
    Ok(json!({"counts": counts, "media_files": files.len()}))
}

/// Inside the caller's write transaction (the global write lock is held).
pub fn purge(c: &Connection, media: &FsPath, uids: Option<&[String]>) -> ApiResult<Value> {
    let (w, a) = where_of(uids);
    let (victims, keep) = media_victims(c, uids)?;
    let files = victim_files(media, uids, &victims, &keep);
    let mut deleted = Map::new();
    for t in PURGE_TABLES {
        let n = c.execute(
            &format!("DELETE FROM {t}{w}"),
            rusqlite::params_from_iter(a.iter()),
        )?;
        deleted.insert(t.to_string(), json!(n));
    }
    {
        let mut st = c.prepare_cached("DELETE FROM media WHERE user_id=? AND id=?")?;
        for (u, i) in &victims {
            st.execute(params![u, i])?;
        }
    }
    deleted.insert("media".into(), json!(victims.len()));
    let mut n = 0;
    for (u, name) in files {
        if std::fs::remove_file(media.join(u).join(name)).is_ok() {
            n += 1;
        }
    }
    Ok(json!({"deleted": deleted, "media_files": n}))
}
