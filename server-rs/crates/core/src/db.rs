//! SQLite access (SPEC section 18). One serialised writer + a small pool of read connections; every call runs on
//! the blocking pool (`spawn_blocking`), never on the async workers.
//!
//! * journal_mode stays `delete` (the file is shared with the Python CLI/MCP; opt-in WAL via GYMBUDDY_SQLITE_WAL=1),
//!   foreign keys off, busy timeout 5 s, `PRAGMA user_version` untouched.
//! * `write()` = ONE `BEGIN IMMEDIATE` transaction under the process-wide write lock (Python `_lock`): commit when
//!   the closure returns Ok, rollback on Err. Writers wait on an ASYNC lock, so waiting writers never occupy
//!   blocking threads.
//! * Use `conn.prepare_cached(sql)` for repeated statements (each connection keeps a statement cache).
use crate::error::{ApiError, ApiResult};
use parking_lot::Mutex;
use rusqlite::{Connection, OpenFlags, Transaction, TransactionBehavior};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

pub use rusqlite;
pub use rusqlite::params;

pub struct Db {
    path: PathBuf,
    writer: Mutex<Option<Connection>>,
    write_gate: tokio::sync::Mutex<()>,
    readers: Mutex<Vec<Connection>>,
    max_idle: usize,
    /// Bounds concurrent DB work handed to the blocking pool (backpressure; the queue lives in async waiters).
    ops: tokio::sync::Semaphore,
}

/// Set when the opt-in WAL mode is on: every connection then uses synchronous=NORMAL (WAL stays consistent;
/// a power cut may lose the last commits, never corrupts the file).
static WAL_MODE: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

pub fn open_conn(path: &Path) -> rusqlite::Result<Connection> {
    let c = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_CREATE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    c.busy_timeout(Duration::from_secs(5))?;
    c.execute_batch("PRAGMA foreign_keys=OFF;")?;
    if WAL_MODE.load(std::sync::atomic::Ordering::Relaxed) {
        c.execute_batch("PRAGMA synchronous=NORMAL;")?;
    }
    c.set_prepared_statement_cache_capacity(64);
    Ok(c)
}

/// Column names of `table` (empty when the table does not exist). `table` is always a code constant.
pub fn columns(c: &Connection, table: &str) -> rusqlite::Result<Vec<String>> {
    let mut st = c.prepare(&format!("PRAGMA table_info({table})"))?;
    let rows = st.query_map([], |r| r.get::<_, String>(1))?;
    rows.collect()
}

pub fn table_exists(c: &Connection, table: &str) -> rusqlite::Result<bool> {
    let n: i64 = c.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?",
        [table],
        |r| r.get(0),
    )?;
    Ok(n > 0)
}

/// Additive migration step: `ALTER TABLE t ADD COLUMN name decl` when missing. True when added.
pub fn add_column(c: &Connection, table: &str, name: &str, decl: &str) -> rusqlite::Result<bool> {
    if columns(c, table)?.iter().any(|x| x == name) {
        return Ok(false);
    }
    c.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN {name} {decl}"))?;
    Ok(true)
}

impl Db {
    pub fn open(path: &Path, readers: usize, wal: bool) -> rusqlite::Result<Arc<Db>> {
        if let Some(p) = path.parent() {
            let _ = std::fs::create_dir_all(p);
        }
        let w = open_conn(path)?;
        if wal {
            WAL_MODE.store(true, std::sync::atomic::Ordering::Relaxed);
            w.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")?;
        }
        Ok(Arc::new(Db {
            path: path.to_path_buf(),
            writer: Mutex::new(Some(w)),
            write_gate: tokio::sync::Mutex::new(()),
            readers: Mutex::new(Vec::new()),
            max_idle: readers.max(1),
            ops: tokio::sync::Semaphore::new(64),
        }))
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    fn take_reader(&self) -> rusqlite::Result<Connection> {
        if let Some(c) = self.readers.lock().pop() {
            return Ok(c);
        }
        open_conn(&self.path)
    }

    fn give_reader(&self, c: Connection) {
        let mut g = self.readers.lock();
        if g.len() < self.max_idle {
            g.push(c);
        }
    }

    /// Run a read-only closure on a pooled connection (blocking pool).
    pub async fn read<F, T>(self: &Arc<Self>, f: F) -> ApiResult<T>
    where
        F: FnOnce(&Connection) -> ApiResult<T> + Send + 'static,
        T: Send + 'static,
    {
        let _permit = self.ops.acquire().await.map_err(ApiError::internal)?;
        let db = self.clone();
        tokio::task::spawn_blocking(move || db.read_blocking(f)).await?
    }

    /// Blocking variant for code already on a blocking thread / background thread.
    pub fn read_blocking<F, T>(&self, f: F) -> ApiResult<T>
    where
        F: FnOnce(&Connection) -> ApiResult<T>,
    {
        let c = self.take_reader()?;
        let out = f(&c);
        // a connection is only reused when it is not inside a transaction
        if c.is_autocommit() {
            self.give_reader(c);
        }
        out
    }

    /// Run `f` inside ONE write transaction under the global write lock. Ok -> COMMIT, Err -> ROLLBACK.
    pub async fn write<F, T>(self: &Arc<Self>, f: F) -> ApiResult<T>
    where
        F: FnOnce(&Transaction) -> ApiResult<T> + Send + 'static,
        T: Send + 'static,
    {
        let _gate = self.write_gate.lock().await;
        let _permit = self.ops.acquire().await.map_err(ApiError::internal)?;
        let db = self.clone();
        tokio::task::spawn_blocking(move || db.write_blocking(f)).await?
    }

    /// Blocking variant (background threads). Takes the same writer connection lock.
    pub fn write_blocking<F, T>(&self, f: F) -> ApiResult<T>
    where
        F: FnOnce(&Transaction) -> ApiResult<T>,
    {
        let mut g = self.writer.lock();
        if g.is_none() {
            *g = Some(open_conn(&self.path)?);
        }
        let conn = g.as_mut().expect("writer connection");
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        match f(&tx) {
            Ok(v) => {
                tx.commit()?;
                Ok(v)
            }
            Err(e) => {
                let _ = tx.rollback();
                Err(e)
            }
        }
    }

    /// Run a closure with the raw writer connection and NO implicit transaction (migrations, VACUUM-free tasks).
    pub fn with_writer_raw<F, T>(&self, f: F) -> ApiResult<T>
    where
        F: FnOnce(&mut Connection) -> ApiResult<T>,
    {
        let mut g = self.writer.lock();
        if g.is_none() {
            *g = Some(open_conn(&self.path)?);
        }
        f(g.as_mut().expect("writer connection"))
    }

    /// SQLite ONLINE BACKUP of the live database into `dest` (a complete, consistent file).
    pub fn backup_to(&self, dest: &Path) -> ApiResult<()> {
        let src = open_conn(&self.path)?;
        let mut dst = Connection::open(dest)?;
        {
            let b = rusqlite::backup::Backup::new(&src, &mut dst)?;
            b.run_to_completion(256, Duration::from_millis(5), None)?;
        }
        dst.close().map_err(|(_, e)| ApiError::from(e))?;
        Ok(())
    }

    /// Drop idle readers (e.g. before shutdown).
    pub fn close_idle(&self) {
        self.readers.lock().clear();
    }
}

/// Small helpers for rows read by NAME (migrated files have later columns at the end).
pub trait RowExt {
    fn s(&self, col: &str) -> rusqlite::Result<String>;
    fn os(&self, col: &str) -> rusqlite::Result<Option<String>>;
    fn i(&self, col: &str) -> rusqlite::Result<i64>;
    fn oi(&self, col: &str) -> rusqlite::Result<Option<i64>>;
    fn of(&self, col: &str) -> rusqlite::Result<Option<f64>>;
    fn b(&self, col: &str) -> rusqlite::Result<bool>;
    /// Any column as a JSON value (INTEGER -> int, REAL -> float, TEXT -> string, NULL -> null, BLOB -> null).
    fn v(&self, col: &str) -> rusqlite::Result<serde_json::Value>;
}

impl RowExt for rusqlite::Row<'_> {
    fn s(&self, col: &str) -> rusqlite::Result<String> {
        Ok(self.get::<_, Option<String>>(col)?.unwrap_or_default())
    }
    fn os(&self, col: &str) -> rusqlite::Result<Option<String>> {
        self.get(col)
    }
    fn i(&self, col: &str) -> rusqlite::Result<i64> {
        Ok(self.get::<_, Option<i64>>(col)?.unwrap_or(0))
    }
    fn oi(&self, col: &str) -> rusqlite::Result<Option<i64>> {
        self.get(col)
    }
    fn of(&self, col: &str) -> rusqlite::Result<Option<f64>> {
        self.get(col)
    }
    fn b(&self, col: &str) -> rusqlite::Result<bool> {
        Ok(self.get::<_, Option<i64>>(col)?.unwrap_or(0) != 0)
    }
    fn v(&self, col: &str) -> rusqlite::Result<serde_json::Value> {
        use rusqlite::types::ValueRef;
        let idx = self.as_ref().column_index(col)?;
        Ok(match self.get_ref(idx)? {
            ValueRef::Null => serde_json::Value::Null,
            ValueRef::Integer(i) => serde_json::Value::from(i),
            ValueRef::Real(f) => crate::pyjson::float_value(f),
            ValueRef::Text(t) => serde_json::Value::String(String::from_utf8_lossy(t).into_owned()),
            ValueRef::Blob(_) => serde_json::Value::Null,
        })
    }
}
