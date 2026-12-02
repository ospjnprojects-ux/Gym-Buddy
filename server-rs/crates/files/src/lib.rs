//! gb-files: feedback media (SPEC 7), the end-to-end encrypted vault + phone devices (SPEC 8) and purge
//! (`POST /api/me/purge`, used by /admin and /control purge too). Port of media.py + vault.py.
//!
//! Uploads are streamed chunk by chunk to `.part` files (limits and quotas enforced while streaming) and renamed
//! atomically; downloads stream with Range through `gb_core::files::serve_file`. User ids are checked to be 32 hex
//! before any path is built; media/vault ids are checked by hand-written patterns. No id is ever logged.
#![forbid(unsafe_code)]
// gb_core::ApiError is large by design (it carries the whole error body); boxing it is a core decision.
#![allow(clippy::result_large_err)]
use gb_core::prelude::*;

mod common;
mod devices;
mod media;
mod purge;
mod recovery;
mod vault;

pub use recovery::{lock_seconds_for, PERMANENT_UNTIL};

/// Phone routes: /api/media/*, /api/vault*, /api/devices*, /api/me/purge.
pub fn router() -> Router<AppState> {
    Router::new()
        .merge(media::routes())
        .merge(vault::routes())
        .merge(recovery::routes())
        .merge(devices::routes())
        .route("/api/me/purge", post(purge_me))
}

/// Admin routes (full paths under /admin): media, vault, devices.
pub fn admin_router() -> Router<AppState> {
    Router::new()
        .merge(media::admin_routes())
        .merge(devices::admin_routes())
}

/// Background jobs of this crate: the stale `.part` sweep (older than 3 days) of `<data>/vault/<uid>/` and
/// `<data>/media/<uid>/`, at start and then hourly. Called once at start (inside the tokio runtime).
pub fn start_background(st: &AppState) {
    let st = st.clone();
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(std::time::Duration::from_secs(3600));
        loop {
            tick.tick().await;
            if st.is_shutting_down() {
                break;
            }
            let (v, m) = (common::vault_dir(&st), common::media_dir(&st));
            let n = tokio::task::spawn_blocking(move || {
                common::sweep_tree(&v) + common::sweep_tree(&m)
            })
            .await
            .unwrap_or(0);
            if n > 0 {
                st.logbook.emit(
                    "INFO",
                    "system",
                    &format!("removed {n} stale partial upload(s)"),
                );
            }
        }
    });
}

/// `None` (all users, Python `uids=None`) when `uids` is empty, else that list.
fn scope(uids: &[String]) -> Option<&[String]> {
    if uids.is_empty() {
        None
    } else {
        Some(uids)
    }
}

/// `/admin/purge/preview` numbers for these users: `{"counts":{table:n,...,"media":n},"media_files":n}`.
/// An EMPTY list means every user (Python `scope="all"`, also legacy rows without an owner). The caller checks
/// that a named user exists (404) first.
pub async fn purge_preview(st: &AppState, uids: Vec<String>) -> ApiResult<Value> {
    let media = common::media_dir(st);
    st.db
        .read(move |c| purge::preview(c, &media, scope(&uids)))
        .await
}

/// Hard-delete the synced data of these users (Python `media.purge`):
/// `{"deleted":{"<table>":n,...,"media":n},"media_files":n}`. An EMPTY list means every user (scope "all").
/// Runs in one write transaction under the global write lock. No backup is made.
pub async fn purge_users(st: &AppState, uids: Vec<String>) -> ApiResult<Value> {
    let media = common::media_dir(st);
    st.db
        .write(move |tx| purge::purge(tx, &media, scope(&uids)))
        .await
}

/// Total bytes of feedback media (all users) for /admin/status.
pub async fn media_total_bytes(st: &AppState) -> ApiResult<i64> {
    st.db.read(|c| media::total_bytes(c, None, None)).await
}

/// Vault numbers of one user on an open connection (for /admin/users in other crates):
/// `{items, bytes, media_bytes, media_files, last_seq, last_upload_at}`.
pub fn vault_stats_conn(c: &rusqlite::Connection, uid: &str) -> ApiResult<Map<String, Value>> {
    vault::stats_for(c, uid)
}

/// Vault recovery flags `{exists, locked}` of one user on an open connection (for /admin/users).
pub fn recovery_summary_conn(c: &rusqlite::Connection, uid: &str) -> ApiResult<Value> {
    recovery::summary(c, uid)
}

/// "Delete my synced data" (token only: no rate bucket, no 426).
async fn purge_me(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    let res = purge_users(&st, vec![u.id]).await?;
    let mut m = Map::new();
    m.insert("ok".into(), json!(true));
    if let Value::Object(r) = res {
        m.extend(r);
    }
    Ok(Json(Value::Object(m)))
}
