//! gb-sync: `POST /api/sync` and the per-user GET lists (SPEC 6). Port of main.py sync + mcp_tools.py cleaners.
//!
//! * `model`: the pydantic request models (validation, 422 for the whole request).
//! * `clean`: the lenient cleaners (1:1 with Python, golden vectors in tests/vectors.json).
//! * `merge`: LWW upsert, read-back since/server_modified, row shapes, list queries.
//! * `py`: Python built-in semantics the cleaners rely on (strip, str/repr, float(), Unicode digits).
#![forbid(unsafe_code)]
// ApiError (gb-core) is a large enum by design; every handler returns it.
#![allow(clippy::result_large_err)]
use gb_core::extract::query_map;
use gb_core::prelude::*;

pub mod clean;
pub mod merge;
pub mod model;
pub mod py;
mod pytables;

/// Phone routes of this crate (full paths).
pub fn router() -> Router<AppState> {
    let mut r = Router::new().route("/api/sync", post(sync));
    for path in [
        "/api/workouts",
        "/api/routines",
        "/api/notes",
        "/api/gyms",
        "/api/machines",
        "/api/exercise_defs",
        "/api/day_marks",
        "/api/feedback",
        "/api/food",
    ] {
        r = r.route(
            path,
            get(move |st: State<AppState>, u: SyncUser, uri: http::Uri| list(st, u, uri, path)),
        );
    }
    r
}

async fn sync(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    JsonBody(body): JsonBody<Value>,
) -> ApiResult<Json<Value>> {
    let req = model::validate(&body)?;
    // G1-A: an update notice rides every sync answer (the phone then checks at once)
    let ver = st.read_version().await;
    let pick = |k: &str| ver.get(k).cloned().unwrap_or(Value::Null);
    let app =
        json!({"version": pick("version"), "build": pick("build"), "min_build": pick("min_build")});
    let uid = u.id;
    let out = st
        .db
        .write(move |tx| {
            // KNOWN_ISSUES K8: an account deleted while this request waited for the lock writes nothing
            let alive = tx
                .prepare_cached("SELECT 1 FROM users WHERE id=?")?
                .query_row([&uid], |_| Ok(()))
                .optional()?
                .is_some();
            if !alive {
                return Err(ApiError::unauthorized());
            }
            let srv_now = now_iso();
            merge::sync_answer(tx, &uid, &req, &srv_now, app)
        })
        .await?;
    Ok(Json(Value::Object(out)))
}

async fn list(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    uri: http::Uri,
    path: &'static str,
) -> ApiResult<Json<Value>> {
    let date = if path == "/api/food" {
        query_map(&uri).remove("date")
    } else {
        None
    };
    let uid = u.id;
    let rows = st
        .db
        .read(move |c| merge::list_rows(c, path, &uid, date.as_deref()))
        .await?;
    Ok(Json(Value::Array(rows)))
}
