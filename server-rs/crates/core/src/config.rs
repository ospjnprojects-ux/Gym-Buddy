//! Configuration from the environment (SPEC section 20). Names and defaults match the Python server.
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub struct Config {
    /// GYMBUDDY_DATA: the data folder (default `<repo>/server/data`).
    pub data: PathBuf,
    /// GYMBUDDY_DB: the SQLite file (default `<data>/gymbuddy.db`).
    pub db_path: PathBuf,
    /// GYMBUDDY_PORT (default 8000).
    pub port: u16,
    /// GYMBUDDY_BIND (Rust only, default 0.0.0.0): the listen address.
    pub bind: String,
    /// GYMBUDDY_HOST_IP: LAN address override.
    pub host_ip: Option<String>,
    /// GYMBUDDY_BACKUP_DELAY seconds before the first daily-backup check (default 20).
    pub backup_delay_s: f64,
    /// GYMBUDDY_MEDIA_QUOTA bytes per user (default 2 GiB).
    pub media_quota: u64,
    /// GYMBUDDY_VAULT_QUOTA bytes per user (default 2 GiB).
    pub vault_quota: u64,
    /// GYMBUDDY_CLOUDFLARED: tunnel program (a `.py` path is run with Python: test hook).
    pub cloudflared: PathBuf,
    /// The repository root (where `server/label_worker.py` lives), when it can be found.
    /// GYMBUDDY_ROOT (Rust only) overrides the search.
    pub repo_root: Option<PathBuf>,
    /// GYMBUDDY_SQLITE_WAL=1 (Rust only, opt-in): switch the database to WAL. OFF by default because the SPEC
    /// requires the rollback journal (the Python server, CLI and MCP open the same file).
    pub sqlite_wal: bool,
    /// GYMBUDDY_MAX_CONNECTIONS (Rust only, default 1024): accepted TCP connections at once (backpressure).
    pub max_connections: usize,
    /// GYMBUDDY_WORKERS (Rust only, default 2): tokio worker threads.
    pub workers: usize,
    /// GYMBUDDY_BLOCKING_THREADS (Rust only, default 8): max threads for SQLite / file / scrypt work.
    pub blocking_threads: usize,
    /// GYMBUDDY_DB_READERS (Rust only, default 3): idle read connections kept open.
    pub db_readers: usize,
}

fn env_str(k: &str) -> Option<String> {
    std::env::var(k)
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

fn env_num<T: std::str::FromStr>(k: &str, default: T) -> T {
    env_str(k).and_then(|v| v.parse().ok()).unwrap_or(default)
}

/// Find the repository root: GYMBUDDY_ROOT, else walk up from the executable and the current directory looking for
/// `server/label_worker.py` (the label worker) or `server/main.py`.
pub fn find_repo_root() -> Option<PathBuf> {
    if let Some(r) = env_str("GYMBUDDY_ROOT") {
        return Some(PathBuf::from(r));
    }
    let mut starts: Vec<PathBuf> = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        if let Some(p) = exe.parent() {
            starts.push(p.to_path_buf());
        }
    }
    if let Ok(cwd) = std::env::current_dir() {
        starts.push(cwd);
    }
    for s in starts {
        let mut cur: Option<&Path> = Some(s.as_path());
        while let Some(d) = cur {
            if d.join("server").join("label_worker.py").is_file()
                || d.join("server").join("main.py").is_file()
            {
                return Some(d.to_path_buf());
            }
            cur = d.parent();
        }
    }
    None
}

impl Config {
    /// Read the environment. `port` / `data` override the env (command-line flags).
    pub fn from_env(port: Option<u16>, data: Option<PathBuf>) -> Config {
        let repo_root = find_repo_root();
        let data = data
            .or_else(|| env_str("GYMBUDDY_DATA").map(PathBuf::from))
            .unwrap_or_else(|| match &repo_root {
                Some(r) => r.join("server").join("data"),
                None => PathBuf::from("data"),
            });
        let db_path = env_str("GYMBUDDY_DB")
            .map(PathBuf::from)
            .unwrap_or_else(|| data.join("gymbuddy.db"));
        let port = port.unwrap_or_else(|| env_num("GYMBUDDY_PORT", 8000u16));
        let cloudflared = env_str("GYMBUDDY_CLOUDFLARED")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                let exe = if cfg!(windows) {
                    "cloudflared.exe"
                } else {
                    "cloudflared"
                };
                match &repo_root {
                    Some(r) => r.join("tools").join("cloudflared").join(exe),
                    None => PathBuf::from(exe),
                }
            });
        let gib2: u64 = 2 * 1024 * 1024 * 1024;
        Config {
            data,
            db_path,
            port,
            bind: env_str("GYMBUDDY_BIND").unwrap_or_else(|| "0.0.0.0".into()),
            host_ip: env_str("GYMBUDDY_HOST_IP"),
            backup_delay_s: env_num("GYMBUDDY_BACKUP_DELAY", 20.0f64),
            media_quota: env_num("GYMBUDDY_MEDIA_QUOTA", gib2),
            vault_quota: env_num("GYMBUDDY_VAULT_QUOTA", gib2),
            cloudflared,
            repo_root,
            sqlite_wal: matches!(
                env_str("GYMBUDDY_SQLITE_WAL").as_deref(),
                Some("1") | Some("true") | Some("yes")
            ),
            max_connections: env_num("GYMBUDDY_MAX_CONNECTIONS", 1024usize).max(8),
            workers: env_num("GYMBUDDY_WORKERS", 2usize).clamp(1, 64),
            blocking_threads: env_num("GYMBUDDY_BLOCKING_THREADS", 8usize).clamp(2, 256),
            db_readers: env_num("GYMBUDDY_DB_READERS", 3usize).clamp(1, 64),
        }
    }

    pub fn apk_path(&self) -> PathBuf {
        self.data.join("apk").join("gymbuddy.apk")
    }
    pub fn version_json(&self) -> PathBuf {
        self.data.join("version.json")
    }
    pub fn settings_path(&self) -> PathBuf {
        self.data.join("settings.json")
    }
    pub fn admin_token_path(&self) -> PathBuf {
        self.data.join("admin_token")
    }
    /// `<repo>/x` when the repo root is known, else None.
    pub fn repo_path(&self, rel: &str) -> Option<PathBuf> {
        self.repo_root.as_ref().map(|r| r.join(rel))
    }
}
