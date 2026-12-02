//! gymbuddy-server: the GymBuddy server in Rust (drop-in for the Python reference server, docs/api/SPEC.md).
//!
//! Subcommands: `run` (default), `version`, `check-config`, `backup [--list]`, `help`.
//! Options: `--port N`, `--data DIR` (override GYMBUDDY_PORT / GYMBUDDY_DATA).
#![forbid(unsafe_code)]
#![allow(clippy::result_large_err)]

#[cfg(target_env = "musl")]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod auth_routes;
mod cli;
mod lenient;
mod middleware;
mod public;
mod qr;
mod serve;

use axum::extract::DefaultBodyLimit;
use axum::Router;
use gb_core::config::Config;
use gb_core::db::Db;
use gb_core::logbook::Logbook;
use gb_core::state::AppState;
use std::path::PathBuf;
use std::process::ExitCode;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

pub struct Args {
    pub cmd: String,
    pub port: Option<u16>,
    pub data: Option<PathBuf>,
    pub rest: Vec<String>,
}

fn parse_args() -> Result<Args, String> {
    let mut it = std::env::args().skip(1);
    let mut a = Args {
        cmd: String::new(),
        port: None,
        data: None,
        rest: vec![],
    };
    while let Some(x) = it.next() {
        match x.as_str() {
            "--port" | "-p" => {
                let v = it.next().ok_or("--port needs a value")?;
                a.port = Some(v.parse().map_err(|_| format!("bad port: {v}"))?);
            }
            "--data" | "-d" => {
                a.data = Some(PathBuf::from(it.next().ok_or("--data needs a value")?))
            }
            "--help" | "-h" => a.cmd = "help".into(),
            "--version" | "-V" => a.cmd = "version".into(),
            _ if a.cmd.is_empty() && !x.starts_with('-') => a.cmd = x,
            _ => a.rest.push(x),
        }
    }
    if a.cmd.is_empty() {
        a.cmd = "run".into();
    }
    Ok(a)
}

/// Every route of the server, with the middleware stack of SPEC 2.
pub fn build_app(st: AppState) -> Router {
    Router::new()
        .merge(public::router())
        .merge(auth_routes::router())
        .merge(gb_sync::router())
        .merge(gb_files::router())
        .merge(gb_files::admin_router())
        .merge(gb_products::router())
        .merge(gb_products::admin_router())
        .merge(gb_reports::router())
        .merge(gb_reports::admin_router())
        .merge(gb_labels::admin_router())
        .merge(gb_admin::admin_router())
        .merge(gb_admin::control_router())
        .fallback(middleware::not_found)
        .route_layer(axum::middleware::from_fn(middleware::route_marker))
        .layer(DefaultBodyLimit::disable())
        .layer(axum::middleware::from_fn_with_state(
            st.clone(),
            middleware::pipeline,
        ))
        .with_state(st)
}

/// Open the data folder and database (migrations), build the state. Err = refuse to start.
pub fn open_state(cfg: Config) -> Result<AppState, String> {
    std::fs::create_dir_all(&cfg.data)
        .map_err(|e| format!("cannot create the data folder {}: {e}", cfg.data.display()))?;
    for sub in ["apk", "logs"] {
        let _ = std::fs::create_dir_all(cfg.data.join(sub));
    }
    // admin token: created at first start if missing (token_urlsafe(32))
    let tp = cfg.admin_token_path();
    let have = gb_core::util::read_text_sig(&tp)
        .map(|s| !s.trim().is_empty())
        .unwrap_or(false);
    if !have {
        std::fs::write(&tp, gb_core::util::token_urlsafe(32))
            .map_err(|e| format!("cannot write the admin token: {e}"))?;
    }
    let db = Db::open(&cfg.db_path, cfg.db_readers, cfg.sqlite_wal)
        .map_err(|e| format!("cannot open the database: {e}"))?;
    let data = cfg.data.clone();
    let dbp = cfg.db_path.clone();
    db.with_writer_raw(|c| {
        gb_core::migrate::init_db(c, &dbp, &data).map_err(gb_core::error::ApiError::internal)
    })
    .map_err(|e| match e {
        gb_core::error::ApiError::Internal { message, .. } => message,
        other => other.to_string(),
    })?;
    gb_core::account::retry_pending(&cfg.data);
    let lb = Logbook::new(&cfg.data);
    lb.start_writer();
    let st = AppState::new(cfg, db, lb);
    let _ = st
        .hooks
        .photo_stored
        .set(Box::new(|st: &AppState, bc: &str, role: &str| {
            gb_labels::on_photo_stored(st, bc, role)
        }));
    Ok(st)
}

fn main() -> ExitCode {
    let args = match parse_args() {
        Ok(a) => a,
        Err(e) => {
            eprintln!("gymbuddy-server: {e}");
            return ExitCode::from(2);
        }
    };
    match args.cmd.as_str() {
        "run" | "serve" => serve::run(args),
        "version" => {
            println!("gymbuddy-server {VERSION}");
            ExitCode::SUCCESS
        }
        "check-config" => cli::check_config(&args),
        "backup" => cli::backup(&args),
        "help" => {
            cli::help();
            ExitCode::SUCCESS
        }
        other => {
            eprintln!("gymbuddy-server: unknown command '{other}' (try: gymbuddy-server help)");
            ExitCode::from(2)
        }
    }
}
