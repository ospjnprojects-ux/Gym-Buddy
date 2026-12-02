//! `init_db()` (SPEC 18): run at every start, idempotent, ONE `BEGIN IMMEDIATE` transaction.
//!
//! * A fresh file gets exactly `docs/api/SCHEMA.sql` (same DDL text, so `PRAGMA table_info` matches).
//! * An existing file gets only the ADDITIVE steps of the Python server (new tables, `ADD COLUMN` when missing,
//!   indexes), with the same one-time `.bak-vNN` copies before touching it.
//! * Files that would need a TABLE REBUILD (pre-account v0.2 tables without `user_id`, v0.3 workouts with a
//!   NOT NULL `start_at` or without `status`) are REFUSED with a clear message and left untouched: start the
//!   Python server once on such a file (RUST_PORT_PLAN.md section 7).
//! * Never changes `PRAGMA user_version` or the journal mode.
use crate::db::{add_column, columns};
use crate::gs1;
use rusqlite::Connection;
use std::path::Path;

/// Fresh-database DDL, verbatim from SCHEMA.sql (with IF NOT EXISTS).
pub const SCHEMA: &[&str] = &[
    "CREATE TABLE IF NOT EXISTS auth_tokens (
            token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL,
            expires_at TEXT NOT NULL, device_id TEXT)",
    "CREATE TABLE IF NOT EXISTS control_audit (
    id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, device_id TEXT, operator_id TEXT,
    method TEXT NOT NULL, route TEXT NOT NULL, status INTEGER NOT NULL, client_kind TEXT NOT NULL)",
    "CREATE TABLE IF NOT EXISTS control_devices (
    id TEXT PRIMARY KEY, operator_id TEXT NOT NULL, name TEXT NOT NULL, requested_level TEXT NOT NULL,
    level TEXT, status TEXT NOT NULL DEFAULT 'pending', claim_hash TEXT, token_hash TEXT UNIQUE,
    created_at TEXT NOT NULL, approved_at TEXT, claimed_at TEXT, last_seen_at TEXT, revoked_at TEXT)",
    "CREATE TABLE IF NOT EXISTS control_pairings (
    code_hash TEXT PRIMARY KEY, created_at TEXT NOT NULL, expires_at TEXT NOT NULL, used_at TEXT)",
    "CREATE TABLE IF NOT EXISTS day_marks (date TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'other', reason TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, date))",
    "CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY, user_id TEXT NOT NULL, name TEXT NOT NULL, created_at TEXT NOT NULL,
    last_seen_at TEXT NOT NULL, revoked_at TEXT)",
    "CREATE TABLE IF NOT EXISTS diag_groups (
    id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL, acked_at TEXT)",
    "CREATE TABLE IF NOT EXISTS diag_reports (
    id INTEGER PRIMARY KEY AUTOINCREMENT, device_id TEXT NOT NULL, client_id TEXT NOT NULL,
    fingerprint TEXT NOT NULL, kind TEXT NOT NULL, app_version TEXT NOT NULL DEFAULT '', build INTEGER,
    android TEXT NOT NULL DEFAULT '', device_model TEXT NOT NULL DEFAULT '', screen TEXT NOT NULL DEFAULT '',
    error_type TEXT NOT NULL DEFAULT '', message TEXT NOT NULL DEFAULT '', stack TEXT NOT NULL DEFAULT '',
    breadcrumbs TEXT NOT NULL DEFAULT '[]', free_mb INTEGER, total_mb INTEGER,
    occurred_at TEXT NOT NULL, received_at TEXT NOT NULL, UNIQUE(device_id, client_id))",
    "CREATE TABLE IF NOT EXISTS dishes_ref (
        id TEXT PRIMARY KEY, name_en TEXT NOT NULL, name_te TEXT, aliases TEXT NOT NULL DEFAULT '[]',
        category TEXT NOT NULL, ingredients TEXT NOT NULL DEFAULT '[]', method TEXT NOT NULL DEFAULT 'mixed',
        portion TEXT, cooked_weight_g REAL, source TEXT NOT NULL, notes TEXT,
        version INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0)",
    "CREATE TABLE IF NOT EXISTS exercise_defs (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', type TEXT NOT NULL DEFAULT 'strength', machine_id TEXT,
        muscles TEXT NOT NULL DEFAULT '[]', description TEXT NOT NULL DEFAULT '',
        aliases TEXT NOT NULL DEFAULT '[]', extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS feedback (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'other', message TEXT NOT NULL DEFAULT '',
        voice TEXT NOT NULL DEFAULT '[]', app_version TEXT NOT NULL DEFAULT '', screen TEXT,
        created_at TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'new',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS food (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        date TEXT NOT NULL DEFAULT '', time TEXT NOT NULL DEFAULT '', meal TEXT NOT NULL DEFAULT 'other',
        name TEXT NOT NULL DEFAULT '', quantity TEXT, calories REAL NOT NULL DEFAULT 0,
        protein_g REAL, carbs_g REAL, fat_g REAL, barcode TEXT, source TEXT NOT NULL DEFAULT 'manual',
        extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS food_ref_meta (k TEXT PRIMARY KEY, v INTEGER NOT NULL)",
    "CREATE TABLE IF NOT EXISTS food_review (
    user_id TEXT NOT NULL, client_id TEXT NOT NULL, item_id TEXT NOT NULL, field TEXT NOT NULL,
    verdict TEXT NOT NULL, suggestion TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
    at TEXT NOT NULL DEFAULT '', received_at TEXT NOT NULL,
    PRIMARY KEY(user_id, client_id))",
    "CREATE TABLE IF NOT EXISTS gyms (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', lat REAL, lon REAL, radius_m INTEGER NOT NULL DEFAULT 150,
        kind TEXT NOT NULL DEFAULT 'gym',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS ingredients (
        id TEXT PRIMARY KEY, name_en TEXT NOT NULL, name_te TEXT, aliases TEXT NOT NULL DEFAULT '[]',
        grp TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'raw', nutrients TEXT NOT NULL DEFAULT '{}',
        edible_pct REAL, factors TEXT NOT NULL DEFAULT '{}', unit_weights TEXT NOT NULL DEFAULT '{}',
        source TEXT NOT NULL, source_ref TEXT, confidence TEXT NOT NULL DEFAULT 'draft',
        version INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0)",
    "CREATE TABLE IF NOT EXISTS invites (
    id TEXT PRIMARY KEY, code_hash TEXT NOT NULL UNIQUE, hint TEXT NOT NULL DEFAULT '', label TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL, expires_at TEXT, used_at TEXT, used_by TEXT, revoked_at TEXT)",
    "CREATE TABLE IF NOT EXISTS label_corrections (
    id INTEGER PRIMARY KEY AUTOINCREMENT, dedupe_key TEXT NOT NULL UNIQUE, barcode TEXT NOT NULL,
    app_version TEXT NOT NULL DEFAULT '', engine TEXT NOT NULL DEFAULT '', photos TEXT NOT NULL DEFAULT '[]',
    parsed TEXT NOT NULL DEFAULT '{}', confirmed TEXT NOT NULL DEFAULT '{}', corrected TEXT NOT NULL DEFAULT '[]',
    occurred_at TEXT NOT NULL, received_at TEXT NOT NULL)",
    "CREATE TABLE IF NOT EXISTS machines (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'none', location_id TEXT,
        description TEXT NOT NULL DEFAULT '', muscles TEXT NOT NULL DEFAULT '[]', icon TEXT,
        weight TEXT NOT NULL DEFAULT '{}', cardio TEXT, settings_note TEXT NOT NULL DEFAULT '',
        extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS media (
    user_id TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, mime TEXT NOT NULL DEFAULT '',
    bytes INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS notes (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS operators (
    id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL,
    disabled INTEGER NOT NULL DEFAULT 0, failed_count INTEGER NOT NULL DEFAULT 0, locked_until TEXT)",
    "CREATE TABLE IF NOT EXISTS products (
    barcode TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', brand TEXT, quantity TEXT, serving_size_g REAL,
    kcal_100g REAL, protein_100g REAL, carbs_100g REAL, fat_100g REAL, sugars_100g REAL, fiber_100g REAL,
    salt_100g REAL, sat_fat_100g REAL, ingredients_text TEXT,
    source TEXT NOT NULL DEFAULT 'user', created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
    name_te TEXT, ingredients_te TEXT, preservatives_text TEXT,
    analysis_state TEXT NOT NULL DEFAULT 'none', analysis_note TEXT, analysed_at TEXT,
    seen_count INTEGER NOT NULL DEFAULT 0)",
    "CREATE TABLE IF NOT EXISTS routines (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]',
        description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT, extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
    "CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL,
            created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0, contrib_products INTEGER NOT NULL DEFAULT 0, contrib_photos INTEGER NOT NULL DEFAULT 0, last_contrib_at TEXT)",
    "CREATE TABLE IF NOT EXISTS vault_items (
    user_id TEXT NOT NULL, item_id TEXT NOT NULL, seq INTEGER NOT NULL, size INTEGER NOT NULL,
    received_at TEXT NOT NULL, blob BLOB NOT NULL, PRIMARY KEY (user_id, item_id))",
    "CREATE TABLE IF NOT EXISTS vault_media (
    user_id TEXT NOT NULL, id TEXT NOT NULL, bytes INTEGER NOT NULL, created_at TEXT NOT NULL,
    PRIMARY KEY (user_id, id))",
    "CREATE TABLE IF NOT EXISTS vault_meta (
    user_id TEXT PRIMARY KEY, last_seq INTEGER NOT NULL DEFAULT 0, last_upload_at TEXT)",
    "CREATE TABLE IF NOT EXISTS vault_recovery (
    user_id TEXT PRIMARY KEY, auth_hash TEXT NOT NULL, salt TEXT NOT NULL, params TEXT NOT NULL,
    server_secret TEXT NOT NULL, blob BLOB NOT NULL, proof_hash TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 1,
    fails INTEGER NOT NULL DEFAULT 0, locked_until TEXT, updated_at TEXT NOT NULL)",
    "CREATE TABLE IF NOT EXISTS workouts (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', routine_id TEXT,
        date TEXT, day TEXT, start_at TEXT, end_at TEXT,
        status TEXT NOT NULL DEFAULT '',
        start_lat REAL, start_lon REAL, end_lat REAL, end_lon REAL,
        estimated_min INTEGER, gym_id TEXT, gym_name TEXT, gym_lat REAL, gym_lon REAL,
        at_gym INTEGER NOT NULL DEFAULT 0, manual INTEGER NOT NULL DEFAULT 0,
        extra TEXT NOT NULL DEFAULT '{}',
        description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT,
        exercises TEXT NOT NULL DEFAULT '[]', updated_at TEXT NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0, device_id TEXT,
        server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id))",
];

pub const INDEXES: &[&str] = &[
    "CREATE INDEX IF NOT EXISTS idx_devices_user ON devices(user_id)",
    "CREATE INDEX IF NOT EXISTS idx_diag_fp ON diag_reports(fingerprint, received_at)",
    "CREATE INDEX IF NOT EXISTS idx_diag_recv ON diag_reports(received_at)",
    "CREATE INDEX IF NOT EXISTS idx_dishes_ref_ver ON dishes_ref(version)",
    "CREATE INDEX IF NOT EXISTS idx_food_review_item ON food_review(item_id, field)",
    "CREATE INDEX IF NOT EXISTS idx_ingredients_ver ON ingredients(version)",
    "CREATE INDEX IF NOT EXISTS idx_lc_barcode ON label_corrections(barcode)",
    "CREATE INDEX IF NOT EXISTS idx_vault_items_seq ON vault_items(user_id, seq)",
];

/// Per-user synced tables (key `(user_id, id)`, day_marks `(user_id, date)`).
pub const SYNC_TABLES: [&str; 9] = [
    "notes",
    "workouts",
    "routines",
    "day_marks",
    "gyms",
    "machines",
    "exercise_defs",
    "feedback",
    "food",
];

const W_COLS: &[(&str, &str)] = &[
    ("name", "TEXT NOT NULL DEFAULT ''"),
    ("routine_id", "TEXT"),
    ("status", "TEXT NOT NULL DEFAULT ''"),
    ("estimated_min", "INTEGER"),
    ("gym_id", "TEXT"),
    ("gym_name", "TEXT"),
    ("gym_lat", "REAL"),
    ("gym_lon", "REAL"),
    ("at_gym", "INTEGER NOT NULL DEFAULT 0"),
    ("manual", "INTEGER NOT NULL DEFAULT 0"),
    ("extra", "TEXT NOT NULL DEFAULT '{}'"),
    ("description", "TEXT NOT NULL DEFAULT ''"),
    ("color", "TEXT"),
    ("icon", "TEXT"),
];
const ROUTINE_COLS: &[(&str, &str)] = &[
    ("description", "TEXT NOT NULL DEFAULT ''"),
    ("color", "TEXT"),
    ("icon", "TEXT"),
    ("extra", "TEXT NOT NULL DEFAULT '{}'"),
];
const USER_COLS: &[(&str, &str)] = &[
    ("disabled", "INTEGER NOT NULL DEFAULT 0"),
    ("contrib_products", "INTEGER NOT NULL DEFAULT 0"),
    ("contrib_photos", "INTEGER NOT NULL DEFAULT 0"),
    ("last_contrib_at", "TEXT"),
];
const PRODUCT_V13_COLS: &[(&str, &str)] = &[
    ("name_te", "TEXT"),
    ("ingredients_te", "TEXT"),
    ("preservatives_text", "TEXT"),
    ("analysis_state", "TEXT NOT NULL DEFAULT 'none'"),
    ("analysis_note", "TEXT"),
    ("analysed_at", "TEXT"),
    ("seen_count", "INTEGER NOT NULL DEFAULT 0"),
];
const NUTRIENT_COLS: [&str; 8] = [
    "kcal_100g",
    "protein_100g",
    "carbs_100g",
    "fat_100g",
    "sugars_100g",
    "fiber_100g",
    "salt_100g",
    "sat_fat_100g",
];

fn has(cols: &[String], c: &str) -> bool {
    cols.iter().any(|x| x == c)
}

fn backup_once(db_path: &Path, suffix: &str) -> Result<(), String> {
    let mut name = db_path.as_os_str().to_owned();
    name.push(format!(".bak-{suffix}"));
    let bak = std::path::PathBuf::from(name);
    if !bak.exists() {
        std::fs::copy(db_path, &bak)
            .map_err(|e| format!("could not write the one-time backup {}: {e}", bak.display()))?;
    }
    Ok(())
}

/// Run the migrations. Err(text) = refuse to start (nothing was changed).
pub fn init_db(c: &mut Connection, db_path: &Path, data: &Path) -> Result<(), String> {
    let e = |x: rusqlite::Error| x.to_string();
    // ---- refuse layouts that need a table rebuild (Python performs those; see module docs)
    for t in SYNC_TABLES {
        let cols = columns(c, t).map_err(e)?;
        if !cols.is_empty() && !has(&cols, "user_id") {
            return Err(format!(
                "the database {} is older than the v0.13 layout (table '{t}' has no user_id column). \
                 Start the Python server once on this file to migrate it, then start the Rust server again. \
                 Nothing was changed.",
                db_path.display()
            ));
        }
    }
    {
        let mut st = c.prepare("PRAGMA table_info(workouts)").map_err(e)?;
        let info: Vec<(String, i64)> = st
            .query_map([], |r| Ok((r.get::<_, String>(1)?, r.get::<_, i64>(3)?)))
            .map_err(e)?
            .flatten()
            .collect();
        if !info.is_empty()
            && (!info.iter().any(|(n, _)| n == "status")
                || info.iter().any(|(n, nn)| n == "start_at" && *nn != 0))
        {
            return Err(format!(
                "the database {} is older than the v0.13 layout (v0.3 workouts table). Start the Python server once \
                 on this file to migrate it. Nothing was changed.",
                db_path.display()
            ));
        }
    }
    // ---- one-time copies before the additive steps (same names as Python)
    let cols = |c: &Connection, t: &str| columns(c, t).unwrap_or_default();
    let exists = db_path.is_file()
        && std::fs::metadata(db_path)
            .map(|m| m.len() > 0)
            .unwrap_or(false);
    if exists {
        let had_data = ["notes", "workouts", "routines"]
            .iter()
            .any(|t| !cols(c, t).is_empty());
        if had_data && (cols(c, "gyms").is_empty() || !has(&cols(c, "workouts"), "extra")) {
            backup_once(db_path, "v04")?;
        }
        if had_data && cols(c, "feedback").is_empty() {
            backup_once(db_path, "v05")?;
        }
        let ucols = cols(c, "users");
        if !ucols.is_empty() && !has(&ucols, "contrib_products") {
            backup_once(db_path, "v06")?;
        }
        let rcols = cols(c, "routines");
        if !rcols.is_empty() && (!has(&rcols, "color") || cols(c, "day_marks").is_empty()) {
            backup_once(db_path, "v07")?;
        }
        if !rcols.is_empty()
            && (cols(c, "machines").is_empty()
                || cols(c, "exercise_defs").is_empty()
                || !has(&cols(c, "gyms"), "kind"))
        {
            backup_once(db_path, "v08")?;
        }
        let pcols = cols(c, "products");
        if !pcols.is_empty() && !has(&pcols, "analysis_state") {
            backup_once(db_path, "v13")?;
        }
        let fcols = cols(c, "food");
        if !fcols.is_empty() && has(&fcols, "user_id") && !has(&fcols, "extra") {
            backup_once(db_path, "v17")?;
        }
    }
    let pcols0 = cols(c, "products");
    let need13 = !pcols0.is_empty() && !has(&pcols0, "analysis_state");

    let tx = c
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        .map_err(e)?;
    for ddl in SCHEMA {
        tx.execute_batch(ddl).map_err(e)?;
    }
    for (col, typ) in USER_COLS {
        add_column(&tx, "users", col, typ).map_err(e)?;
    }
    add_column(&tx, "auth_tokens", "device_id", "TEXT").map_err(e)?;
    for (col, typ) in W_COLS {
        add_column(&tx, "workouts", col, typ).map_err(e)?;
    }
    tx.execute_batch(
        "UPDATE workouts SET status = CASE WHEN end_at IS NOT NULL AND end_at != '' THEN 'done' \
         WHEN start_at IS NOT NULL AND start_at != '' THEN 'running' ELSE 'planned' END \
         WHERE status NOT IN ('planned','running','done')",
    )
    .map_err(e)?;
    for (col, typ) in ROUTINE_COLS {
        add_column(&tx, "routines", col, typ).map_err(e)?;
    }
    add_column(&tx, "gyms", "kind", "TEXT NOT NULL DEFAULT 'gym'").map_err(e)?;
    add_column(&tx, "food", "extra", "TEXT NOT NULL DEFAULT '{}'").map_err(e)?;
    for t in SYNC_TABLES {
        tx.execute_batch(&format!(
            "CREATE INDEX IF NOT EXISTS idx_{t}_upd ON {t}(user_id, updated_at)"
        ))
        .map_err(e)?;
        tx.execute_batch(&format!(
            "CREATE INDEX IF NOT EXISTS idx_{t}_srv ON {t}(user_id, server_modified)"
        ))
        .map_err(e)?;
    }
    for (col, typ) in PRODUCT_V13_COLS {
        add_column(&tx, "products", col, typ).map_err(e)?;
    }
    if need13 {
        let cond = NUTRIENT_COLS
            .iter()
            .map(|x| format!("{x} IS NULL"))
            .collect::<Vec<_>>()
            .join(" AND ");
        let bcs: Vec<String> = {
            let mut st = tx
                .prepare(&format!("SELECT barcode FROM products WHERE {cond}"))
                .map_err(e)?;
            let v = st
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(e)?
                .flatten()
                .collect();
            v
        };
        for bc in bcs {
            if crate::util::is_barcode(&bc)
                && gs1::ROLES
                    .iter()
                    .any(|r| gs1::photo_file(data, &bc, r).is_some())
            {
                tx.execute(
                    "UPDATE products SET analysis_state='processing' WHERE barcode=?",
                    [&bc],
                )
                .map_err(e)?;
            }
        }
    }
    for ddl in INDEXES {
        tx.execute_batch(ddl).map_err(e)?;
    }
    tx.commit().map_err(e)?;
    Ok(())
}
