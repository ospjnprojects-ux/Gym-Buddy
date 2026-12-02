//! Database backups (SPEC 22, service.py): SQLite ONLINE BACKUP to `<name>.part`, then atomic rename.
//! Names use LOCAL time (KNOWN_ISSUES K5). Manual backups are never pruned; the newest 7 daily files are kept.
use crate::time;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

pub const KEEP_DAILY: usize = 7;

fn is_daily(name: &str) -> bool {
    // ^gymbuddy-daily-\d{8}\.db$
    name.strip_prefix("gymbuddy-daily-")
        .and_then(|r| r.strip_suffix(".db"))
        .map(|d| d.len() == 8 && d.bytes().all(|b| b.is_ascii_digit()))
        .unwrap_or(false)
}

/// Online backup of the database at `db_path` into `dest` (via `dest.part`).
pub fn online_backup(db_path: &Path, dest: &Path) -> Result<(), String> {
    let mut part = dest.as_os_str().to_owned();
    part.push(".part");
    let part = PathBuf::from(part);
    let _ = std::fs::remove_file(&part);
    let run = || -> rusqlite::Result<()> {
        let src = crate::db::open_conn(db_path)?;
        let mut dst = rusqlite::Connection::open(&part)?;
        {
            let b = rusqlite::backup::Backup::new(&src, &mut dst)?;
            b.run_to_completion(256, std::time::Duration::from_millis(5), None)?;
        }
        dst.close().map_err(|(_, e)| e)?;
        Ok(())
    };
    if let Err(e) = run() {
        let _ = std::fs::remove_file(&part);
        return Err(format!("sqlite3.Error: {e}"));
    }
    std::fs::rename(&part, dest).map_err(|e| format!("OSError: {e}"))
}

/// `<data>/backups/gymbuddy-<LOCAL YYYYmmdd-HHMMSS>[-n].db`
pub fn manual_backup(data: &Path, db_path: &Path) -> Result<PathBuf, String> {
    let d = data.join("backups");
    std::fs::create_dir_all(&d).map_err(|e| format!("OSError: {e}"))?;
    let stamp = time::local_stamp(&time::now());
    let mut dest = d.join(format!("gymbuddy-{stamp}.db"));
    let mut n = 1;
    while dest.exists() {
        dest = d.join(format!("gymbuddy-{stamp}-{n}.db"));
        n += 1;
    }
    online_backup(db_path, &dest)?;
    Ok(dest)
}

/// One `gymbuddy-daily-<LOCAL YYYYMMDD>.db` per day; keeps the newest `keep` daily files. None = today's exists.
pub fn daily_backup(data: &Path, db_path: &Path, keep: usize) -> Result<Option<PathBuf>, String> {
    let d = data.join("backups");
    std::fs::create_dir_all(&d).map_err(|e| format!("OSError: {e}"))?;
    let dest = d.join(format!(
        "gymbuddy-daily-{}.db",
        time::local_day(&time::now())
    ));
    if dest.exists() {
        return Ok(None);
    }
    online_backup(db_path, &dest)?;
    let mut daily: Vec<PathBuf> = std::fs::read_dir(&d)
        .map(|rd| {
            rd.flatten()
                .map(|e| e.path())
                .filter(|p| {
                    p.file_name()
                        .and_then(|n| n.to_str())
                        .map(is_daily)
                        .unwrap_or(false)
                })
                .collect()
        })
        .unwrap_or_default();
    daily.sort();
    if daily.len() > keep {
        for old in &daily[..daily.len() - keep] {
            let _ = std::fs::remove_file(old);
        }
    }
    Ok(Some(dest))
}

/// `[{name,bytes,daily,modified}]` sorted by name (`modified` = LOCAL `YYYY-MM-DDTHH:MM:SS`).
pub fn list_backups(data: &Path) -> Vec<Value> {
    let d = data.join("backups");
    let mut files: Vec<PathBuf> = std::fs::read_dir(&d)
        .map(|rd| {
            rd.flatten()
                .map(|e| e.path())
                .filter(|p| {
                    p.is_file()
                        && p.file_name()
                            .and_then(|n| n.to_str())
                            .map(|n| n.starts_with("gymbuddy-") && n.ends_with(".db"))
                            .unwrap_or(false)
                })
                .collect()
        })
        .unwrap_or_default();
    files.sort();
    files
        .iter()
        .filter_map(|p| {
            let m = std::fs::metadata(p).ok()?;
            let name = p.file_name()?.to_str()?.to_string();
            let modified: chrono::DateTime<chrono::Utc> = m.modified().ok()?.into();
            Some(json!({"name": name, "bytes": m.len(), "daily": is_daily(&name), "modified": time::local_iso_secs(&modified)}))
        })
        .collect()
}
