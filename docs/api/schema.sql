-- GymBuddy SQLite schema: a FRESH database exactly as the Python reference server creates it
-- (main.init_db() run against an empty throwaway data dir on 2026-12-02, app 0.17.0+43, git 7cc5c89).
-- Dumped from sqlite_master (tables first, then indexes). 31 tables incl. sqlite_sequence, 26 indexes.
--
-- MUST MATCH EXACTLY for a drop-in server: table names, column names, types, defaults, NOT NULL, primary keys,
-- UNIQUE constraints and index names. The Rust server must open an existing file unchanged.
-- Notes (details in SPEC.md section 18):
--  * A database MIGRATED from an older release has the same tables/columns, but columns added later by
--    ALTER TABLE sit at the END of the table (e.g. users.disabled/contrib_*, workouts.* v0.5 columns,
--    food.extra). Always read and write columns BY NAME, never by position.
--  * No PRAGMA user_version is used (it is 0). The schema "version" is detected from which tables/columns exist.
--  * journal_mode = delete (SQLite default rollback journal), foreign_keys OFF, busy timeout 5 s.
--  * Times are TEXT 'YYYY-MM-DDTHH:MM:SS.ffffffZ' (UTC, 6 fraction digits, literal Z) and are compared as
--    STRINGS (last-write-wins). Booleans are INTEGER 0/1. JSON is TEXT. vault_items.blob and
--    vault_recovery.blob are raw BLOB bytes.
--  * user_id '' = legacy pre-account rows (claimed by the first account created without a proxy).
CREATE TABLE auth_tokens (
            token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, created_at TEXT NOT NULL,
            expires_at TEXT NOT NULL, device_id TEXT);

CREATE TABLE control_audit (
    id INTEGER PRIMARY KEY AUTOINCREMENT, ts TEXT NOT NULL, device_id TEXT, operator_id TEXT,
    method TEXT NOT NULL, route TEXT NOT NULL, status INTEGER NOT NULL, client_kind TEXT NOT NULL);

CREATE TABLE control_devices (
    id TEXT PRIMARY KEY, operator_id TEXT NOT NULL, name TEXT NOT NULL, requested_level TEXT NOT NULL,
    level TEXT, status TEXT NOT NULL DEFAULT 'pending', claim_hash TEXT, token_hash TEXT UNIQUE,
    created_at TEXT NOT NULL, approved_at TEXT, claimed_at TEXT, last_seen_at TEXT, revoked_at TEXT);

CREATE TABLE control_pairings (
    code_hash TEXT PRIMARY KEY, created_at TEXT NOT NULL, expires_at TEXT NOT NULL, used_at TEXT);

CREATE TABLE day_marks (date TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'other', reason TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, date));

CREATE TABLE devices (
    id TEXT PRIMARY KEY, user_id TEXT NOT NULL, name TEXT NOT NULL, created_at TEXT NOT NULL,
    last_seen_at TEXT NOT NULL, revoked_at TEXT);

CREATE TABLE diag_groups (
    id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL, acked_at TEXT);

CREATE TABLE diag_reports (
    id INTEGER PRIMARY KEY AUTOINCREMENT, device_id TEXT NOT NULL, client_id TEXT NOT NULL,
    fingerprint TEXT NOT NULL, kind TEXT NOT NULL, app_version TEXT NOT NULL DEFAULT '', build INTEGER,
    android TEXT NOT NULL DEFAULT '', device_model TEXT NOT NULL DEFAULT '', screen TEXT NOT NULL DEFAULT '',
    error_type TEXT NOT NULL DEFAULT '', message TEXT NOT NULL DEFAULT '', stack TEXT NOT NULL DEFAULT '',
    breadcrumbs TEXT NOT NULL DEFAULT '[]', free_mb INTEGER, total_mb INTEGER,
    occurred_at TEXT NOT NULL, received_at TEXT NOT NULL, UNIQUE(device_id, client_id));

CREATE TABLE dishes_ref (
        id TEXT PRIMARY KEY, name_en TEXT NOT NULL, name_te TEXT, aliases TEXT NOT NULL DEFAULT '[]',
        category TEXT NOT NULL, ingredients TEXT NOT NULL DEFAULT '[]', method TEXT NOT NULL DEFAULT 'mixed',
        portion TEXT, cooked_weight_g REAL, source TEXT NOT NULL, notes TEXT,
        version INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0);

CREATE TABLE exercise_defs (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', type TEXT NOT NULL DEFAULT 'strength', machine_id TEXT,
        muscles TEXT NOT NULL DEFAULT '[]', description TEXT NOT NULL DEFAULT '',
        aliases TEXT NOT NULL DEFAULT '[]', extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE feedback (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'other', message TEXT NOT NULL DEFAULT '',
        voice TEXT NOT NULL DEFAULT '[]', app_version TEXT NOT NULL DEFAULT '', screen TEXT,
        created_at TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'new',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE food (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        date TEXT NOT NULL DEFAULT '', time TEXT NOT NULL DEFAULT '', meal TEXT NOT NULL DEFAULT 'other',
        name TEXT NOT NULL DEFAULT '', quantity TEXT, calories REAL NOT NULL DEFAULT 0,
        protein_g REAL, carbs_g REAL, fat_g REAL, barcode TEXT, source TEXT NOT NULL DEFAULT 'manual',
        extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE food_ref_meta (k TEXT PRIMARY KEY, v INTEGER NOT NULL);

CREATE TABLE food_review (
    user_id TEXT NOT NULL, client_id TEXT NOT NULL, item_id TEXT NOT NULL, field TEXT NOT NULL,
    verdict TEXT NOT NULL, suggestion TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
    at TEXT NOT NULL DEFAULT '', received_at TEXT NOT NULL,
    PRIMARY KEY(user_id, client_id));

CREATE TABLE gyms (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', lat REAL, lon REAL, radius_m INTEGER NOT NULL DEFAULT 150,
        kind TEXT NOT NULL DEFAULT 'gym',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE ingredients (
        id TEXT PRIMARY KEY, name_en TEXT NOT NULL, name_te TEXT, aliases TEXT NOT NULL DEFAULT '[]',
        grp TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'raw', nutrients TEXT NOT NULL DEFAULT '{}',
        edible_pct REAL, factors TEXT NOT NULL DEFAULT '{}', unit_weights TEXT NOT NULL DEFAULT '{}',
        source TEXT NOT NULL, source_ref TEXT, confidence TEXT NOT NULL DEFAULT 'draft',
        version INTEGER NOT NULL, updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0);

CREATE TABLE invites (
    id TEXT PRIMARY KEY, code_hash TEXT NOT NULL UNIQUE, hint TEXT NOT NULL DEFAULT '', label TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL, expires_at TEXT, used_at TEXT, used_by TEXT, revoked_at TEXT);

CREATE TABLE label_corrections (
    id INTEGER PRIMARY KEY AUTOINCREMENT, dedupe_key TEXT NOT NULL UNIQUE, barcode TEXT NOT NULL,
    app_version TEXT NOT NULL DEFAULT '', engine TEXT NOT NULL DEFAULT '', photos TEXT NOT NULL DEFAULT '[]',
    parsed TEXT NOT NULL DEFAULT '{}', confirmed TEXT NOT NULL DEFAULT '{}', corrected TEXT NOT NULL DEFAULT '[]',
    occurred_at TEXT NOT NULL, received_at TEXT NOT NULL);

CREATE TABLE machines (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'none', location_id TEXT,
        description TEXT NOT NULL DEFAULT '', muscles TEXT NOT NULL DEFAULT '[]', icon TEXT,
        weight TEXT NOT NULL DEFAULT '{}', cardio TEXT, settings_note TEXT NOT NULL DEFAULT '',
        extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE media (
    user_id TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, mime TEXT NOT NULL DEFAULT '',
    bytes INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE notes (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE operators (
    id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL, created_at TEXT NOT NULL,
    disabled INTEGER NOT NULL DEFAULT 0, failed_count INTEGER NOT NULL DEFAULT 0, locked_until TEXT);

CREATE TABLE products (
    barcode TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', brand TEXT, quantity TEXT, serving_size_g REAL,
    kcal_100g REAL, protein_100g REAL, carbs_100g REAL, fat_100g REAL, sugars_100g REAL, fiber_100g REAL,
    salt_100g REAL, sat_fat_100g REAL, ingredients_text TEXT,
    source TEXT NOT NULL DEFAULT 'user', created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
    name_te TEXT, ingredients_te TEXT, preservatives_text TEXT,
    analysis_state TEXT NOT NULL DEFAULT 'none', analysis_note TEXT, analysed_at TEXT,
    seen_count INTEGER NOT NULL DEFAULT 0);

CREATE TABLE routines (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '', exercises TEXT NOT NULL DEFAULT '[]',
        description TEXT NOT NULL DEFAULT '', color TEXT, icon TEXT, extra TEXT NOT NULL DEFAULT '{}',
        updated_at TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
        device_id TEXT, server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE TABLE sqlite_sequence(name,seq);

CREATE TABLE users (
            id TEXT PRIMARY KEY, username TEXT NOT NULL UNIQUE, pw_hash TEXT NOT NULL,
            created_at TEXT NOT NULL, disabled INTEGER NOT NULL DEFAULT 0, contrib_products INTEGER NOT NULL DEFAULT 0, contrib_photos INTEGER NOT NULL DEFAULT 0, last_contrib_at TEXT);

CREATE TABLE vault_items (
    user_id TEXT NOT NULL, item_id TEXT NOT NULL, seq INTEGER NOT NULL, size INTEGER NOT NULL,
    received_at TEXT NOT NULL, blob BLOB NOT NULL, PRIMARY KEY (user_id, item_id));

CREATE TABLE vault_media (
    user_id TEXT NOT NULL, id TEXT NOT NULL, bytes INTEGER NOT NULL, created_at TEXT NOT NULL,
    PRIMARY KEY (user_id, id));

CREATE TABLE vault_meta (
    user_id TEXT PRIMARY KEY, last_seq INTEGER NOT NULL DEFAULT 0, last_upload_at TEXT);

CREATE TABLE vault_recovery (
    user_id TEXT PRIMARY KEY, auth_hash TEXT NOT NULL, salt TEXT NOT NULL, params TEXT NOT NULL,
    server_secret TEXT NOT NULL, blob BLOB NOT NULL, proof_hash TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 1,
    fails INTEGER NOT NULL DEFAULT 0, locked_until TEXT, updated_at TEXT NOT NULL);

CREATE TABLE workouts (id TEXT NOT NULL, user_id TEXT NOT NULL DEFAULT '',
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
        server_modified TEXT NOT NULL, PRIMARY KEY(user_id, id));

CREATE INDEX idx_day_marks_srv ON day_marks(user_id, server_modified);

CREATE INDEX idx_day_marks_upd ON day_marks(user_id, updated_at);

CREATE INDEX idx_devices_user ON devices(user_id);

CREATE INDEX idx_diag_fp ON diag_reports(fingerprint, received_at);

CREATE INDEX idx_diag_recv ON diag_reports(received_at);

CREATE INDEX idx_dishes_ref_ver ON dishes_ref(version);

CREATE INDEX idx_exercise_defs_srv ON exercise_defs(user_id, server_modified);

CREATE INDEX idx_exercise_defs_upd ON exercise_defs(user_id, updated_at);

CREATE INDEX idx_feedback_srv ON feedback(user_id, server_modified);

CREATE INDEX idx_feedback_upd ON feedback(user_id, updated_at);

CREATE INDEX idx_food_srv ON food(user_id, server_modified);

CREATE INDEX idx_food_upd ON food(user_id, updated_at);

CREATE INDEX idx_food_review_item ON food_review(item_id, field);

CREATE INDEX idx_gyms_srv ON gyms(user_id, server_modified);

CREATE INDEX idx_gyms_upd ON gyms(user_id, updated_at);

CREATE INDEX idx_ingredients_ver ON ingredients(version);

CREATE INDEX idx_lc_barcode ON label_corrections(barcode);

CREATE INDEX idx_machines_srv ON machines(user_id, server_modified);

CREATE INDEX idx_machines_upd ON machines(user_id, updated_at);

CREATE INDEX idx_notes_srv ON notes(user_id, server_modified);

CREATE INDEX idx_notes_upd ON notes(user_id, updated_at);

CREATE INDEX idx_routines_srv ON routines(user_id, server_modified);

CREATE INDEX idx_routines_upd ON routines(user_id, updated_at);

CREATE INDEX idx_vault_items_seq ON vault_items(user_id, seq);

CREATE INDEX idx_workouts_srv ON workouts(user_id, server_modified);

CREATE INDEX idx_workouts_upd ON workouts(user_id, updated_at);

