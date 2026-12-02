//! The daily backup job (service.py `DailyBackupJob`, SPEC 22): first check `GYMBUDDY_BACKUP_DELAY` seconds after
//! start, then hourly; one `gymbuddy-daily-<LOCAL YYYYMMDD>.db` per day, newest 7 kept. A failure goes to
//! `last_error` and the log and never stops the job.
use gb_core::prelude::*;
use std::time::Duration;

pub const EVERY_S: u64 = 3600;

/// One check (blocking). Returns the written file name when a backup was made.
fn run_once(st: &AppState) -> Option<String> {
    let a = crate::ast(st);
    match gb_core::backup::daily_backup(&st.cfg.data, &st.cfg.db_path, gb_core::backup::KEEP_DAILY)
    {
        Ok(p) => {
            *a.backup_error.lock() = None;
            let name = p.and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()));
            if let Some(n) = &name {
                st.logbook
                    .emit("INFO", "system", &format!("daily backup written: {n}"));
            }
            name
        }
        Err(e) => {
            st.logbook
                .emit("ERROR", "system", &format!("daily backup failed: {e}"));
            *a.backup_error.lock() = Some(e);
            None
        }
    }
}

/// Sleep `d` unless the server shuts down first (-> false).
async fn sleep_or_stop(st: &AppState, d: Duration) -> bool {
    let mut rx = st.shutdown_rx();
    if *rx.borrow() {
        return false;
    }
    tokio::select! {
        _ = tokio::time::sleep(d) => true,
        _ = rx.changed() => false,
    }
}

pub fn start_daily_backup(st: &AppState) {
    let st = st.clone();
    let delay = if st.cfg.backup_delay_s.is_finite() {
        st.cfg.backup_delay_s.max(0.0)
    } else {
        20.0
    };
    tokio::spawn(async move {
        if !sleep_or_stop(&st, Duration::from_secs_f64(delay)).await {
            return;
        }
        loop {
            let st2 = st.clone();
            let _ = tokio::task::spawn_blocking(move || run_once(&st2)).await;
            if !sleep_or_stop(&st, Duration::from_secs(EVERY_S)).await {
                return;
            }
        }
    });
}
