//! gb-admin: the /admin core routes (status, tunnel, registration, invites, clients, shutdown, users, purge,
//! backups, logs, errors, activity, stats, feedback, checkins, MCP config), the control admin routes (operators,
//! pairing, panels, audit, remote-control settings), the /control layer (gate, pairing doors, levels, audit,
//! mirrors), the cloudflared tunnel manager and the daily backup job (SPEC 10, 13, 20, 22).
//! Port of admin.py, control.py, tunnel.py, service.py (+ optional tailscale.py).
#![forbid(unsafe_code)]
// ApiError (gb-core) is the shared error type of every crate; its size is a core decision, not a per-handler one.
#![allow(clippy::result_large_err)]
use gb_core::prelude::*;
use parking_lot::Mutex;
use std::sync::Arc;

mod admin;
mod checkin;
mod control;
mod ctl_admin;
mod jobs;
mod mcp;
mod tailscale;
mod tunnel;

/// Crate-private state (kept in `AppState::ext`).
pub(crate) struct AdminState {
    pub tunnel: Arc<tunnel::Tunnel>,
    /// Last error of the daily backup job (`/admin/backups.last_error`).
    pub backup_error: Mutex<Option<String>>,
    /// (wall seconds, process cpu seconds) of the previous `/admin/stats` call.
    pub cpu_last: Mutex<(f64, f64)>,
    /// Previous host cpu sample (idle, total) for `/admin/stats.host.cpu_pct` (Linux only).
    pub host_cpu_last: Mutex<Option<(u64, u64)>>,
    /// Folder size cache (30 s).
    pub dir_cache: Mutex<std::collections::HashMap<String, (std::time::Instant, f64)>>,
    /// Serialises operator password checks so failure counters cannot be raced (Python `_plock`).
    pub pair_lock: tokio::sync::Mutex<()>,
}

static INIT: Mutex<()> = parking_lot::const_mutex(());

pub(crate) fn ast(st: &AppState) -> Arc<AdminState> {
    if let Some(a) = st.ext_get::<AdminState>() {
        return a;
    }
    let _g = INIT.lock();
    if let Some(a) = st.ext_get::<AdminState>() {
        return a;
    }
    let a = Arc::new(AdminState {
        tunnel: Arc::new(tunnel::Tunnel::new()),
        backup_error: Mutex::new(None),
        cpu_last: Mutex::new((
            gb_core::tracking::now_f(),
            gb_core::sysinfo::process_cpu_s().unwrap_or(0.0),
        )),
        host_cpu_last: Mutex::new(None),
        dir_cache: Mutex::new(Default::default()),
        pair_lock: tokio::sync::Mutex::new(()),
    });
    st.ext_set(a.clone());
    a
}

/// Admin routes (full paths under /admin; the security middleware already enforced the admin rule).
pub fn admin_router() -> Router<AppState> {
    admin::router()
        .merge(mcp::router())
        .merge(ctl_admin::router())
}

/// /control/* routes (full paths).
pub fn control_router() -> Router<AppState> {
    control::router()
}

/// Background jobs: daily backup, tailscale refresh (optional). Called once at start.
pub fn start_background(st: &AppState) {
    let _ = ast(st);
    tunnel::start_background(st);
    jobs::start_daily_backup(st);
    tailscale::start_refresh(st);
    control::warm_up();
}

/// Graceful shutdown: stop the tunnel by its own PID.
pub async fn on_shutdown(st: &AppState) {
    let a = ast(st);
    let st2 = st.clone();
    let _ = tokio::task::spawn_blocking(move || a.tunnel.stop(&st2)).await;
}
