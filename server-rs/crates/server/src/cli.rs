//! Admin subcommands that work without a running server (read-only except `backup`).
use crate::Args;
use gb_core::config::Config;
use std::process::ExitCode;

pub fn help() {
    println!(
        "gymbuddy-server {v}: the GymBuddy server (Rust)

USAGE
  gymbuddy-server [run] [--port N] [--data DIR]   start the server (default command)
  gymbuddy-server version                          print the version
  gymbuddy-server check-config [--data DIR]        show the configuration and check the data folder (changes nothing)
  gymbuddy-server backup [--list] [--data DIR]     SQLite online backup into <data>/backups (or list backups)
  gymbuddy-server help

ENVIRONMENT (same names as the Python server)
  GYMBUDDY_DATA, GYMBUDDY_DB, GYMBUDDY_PORT (8000), GYMBUDDY_HOST_IP, GYMBUDDY_BACKUP_DELAY (20),
  GYMBUDDY_MEDIA_QUOTA, GYMBUDDY_VAULT_QUOTA, GYMBUDDY_CLOUDFLARED
  Rust only: GYMBUDDY_BIND (0.0.0.0), GYMBUDDY_ROOT, GYMBUDDY_WORKERS (2), GYMBUDDY_BLOCKING_THREADS (8),
  GYMBUDDY_DB_READERS (3), GYMBUDDY_MAX_CONNECTIONS (1024), GYMBUDDY_SQLITE_WAL (off)

The Python CLI (`gymbuddy`, server/gymbuddy_cli.py) keeps working against this server for everything else.",
        v = crate::VERSION
    );
}

pub fn check_config(args: &Args) -> ExitCode {
    let cfg = Config::from_env(args.port, args.data.clone());
    let mut ok = true;
    println!("data folder     {}", cfg.data.display());
    println!("database        {}", cfg.db_path.display());
    println!("port            {} (bind {})", cfg.port, cfg.bind);
    println!(
        "LAN address     {}",
        cfg.host_ip
            .clone()
            .unwrap_or_else(|| "(auto-detected)".into())
    );
    println!(
        "repo root       {}",
        cfg.repo_root
            .as_ref()
            .map(|p| p.display().to_string())
            .unwrap_or_else(|| "(not found)".into())
    );
    println!(
        "cloudflared     {} ({})",
        cfg.cloudflared.display(),
        if cfg.cloudflared.is_file() {
            "found"
        } else {
            "missing: tunnel unavailable"
        }
    );
    println!(
        "workers         {} async, {} blocking, {} db readers, max {} connections",
        cfg.workers, cfg.blocking_threads, cfg.db_readers, cfg.max_connections
    );
    println!(
        "journal mode    {}",
        if cfg.sqlite_wal {
            "WAL (GYMBUDDY_SQLITE_WAL=1)"
        } else {
            "delete (as the Python server)"
        }
    );
    if !cfg.data.is_dir() {
        println!("WARNING: the data folder does not exist yet (created at first start)");
    } else {
        let probe = cfg.data.join(format!(".write-test-{}", std::process::id()));
        match std::fs::write(&probe, b"x") {
            Ok(()) => {
                let _ = std::fs::remove_file(&probe);
                println!("data folder     writable");
            }
            Err(e) => {
                ok = false;
                println!("ERROR: the data folder is not writable: {e}");
            }
        }
    }
    println!(
        "admin token     {}",
        if cfg.admin_token_path().is_file() {
            "present"
        } else {
            "missing (created at first start)"
        }
    );
    println!(
        "version.json    {}",
        if cfg.version_json().is_file() {
            "present"
        } else {
            "missing (defaults are served)"
        }
    );
    println!(
        "APK             {}",
        if cfg.apk_path().is_file() {
            "published"
        } else {
            "not published"
        }
    );
    if cfg.db_path.is_file() {
        match rusqlite::Connection::open_with_flags(
            &cfg.db_path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
        ) {
            Ok(c) => {
                let jm: String = c
                    .query_row("PRAGMA journal_mode", [], |r| r.get(0))
                    .unwrap_or_default();
                let n: i64 = c
                    .query_row(
                        "SELECT COUNT(*) FROM sqlite_master WHERE type='table'",
                        [],
                        |r| r.get(0),
                    )
                    .unwrap_or(0);
                let users: i64 = c
                    .query_row("SELECT COUNT(*) FROM users", [], |r| r.get(0))
                    .unwrap_or(-1);
                let old = gb_core::migrate::SYNC_TABLES.iter().any(|t| {
                    let cols = gb_core::db::columns(&c, t).unwrap_or_default();
                    !cols.is_empty() && !cols.iter().any(|x| x == "user_id")
                });
                println!("database        {n} tables, {users} users, journal_mode={jm}");
                if old {
                    ok = false;
                    println!("ERROR: the database is older than the v0.13 layout: start the Python server once to migrate it");
                }
            }
            Err(e) => {
                ok = false;
                println!("ERROR: cannot open the database read-only: {e}");
            }
        }
    } else {
        println!("database        missing (a fresh one is created at first start)");
    }
    let s = gb_core::util::read_json_object(&cfg.settings_path()).unwrap_or_default();
    if let Some(serde_json::Value::Object(l)) = s.get("labels") {
        if let Some(p) = l.get("python").and_then(|x| x.as_str()) {
            println!(
                "label engine    {} ({})",
                p,
                if std::path::Path::new(p).is_file() {
                    "found"
                } else {
                    "missing: label jobs fail fast"
                }
            );
        }
    }
    if ok {
        println!("OK");
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    }
}

pub fn backup(args: &Args) -> ExitCode {
    let cfg = Config::from_env(args.port, args.data.clone());
    if args.rest.iter().any(|a| a == "--list") {
        for b in gb_core::backup::list_backups(&cfg.data) {
            println!(
                "{:<40} {:>12} bytes  {}{}",
                b["name"].as_str().unwrap_or(""),
                b["bytes"],
                b["modified"].as_str().unwrap_or(""),
                if b["daily"].as_bool().unwrap_or(false) {
                    "  (daily)"
                } else {
                    ""
                }
            );
        }
        return ExitCode::SUCCESS;
    }
    if !cfg.db_path.is_file() {
        eprintln!("no database at {}", cfg.db_path.display());
        return ExitCode::from(1);
    }
    match gb_core::backup::manual_backup(&cfg.data, &cfg.db_path) {
        Ok(p) => {
            println!("backup written: {}", p.display());
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("backup failed: {e}");
            ExitCode::from(1)
        }
    }
}
