//! gb-core: everything the GymBuddy feature crates share. See server-rs/README.md for the crate map.
#![deny(unsafe_code)]
// ApiError is the one error type of every handler; boxing it buys nothing measurable here.
#![allow(clippy::result_large_err)]

pub mod account;
pub mod addresses;
pub mod auth;
pub mod backup;
pub mod config;
pub mod db;
pub mod error;
pub mod extract;
pub mod files;
pub mod gs1;
pub mod invites;
pub mod limiter;
pub mod logbook;
pub mod migrate;
pub mod net;
pub mod pyjson;
pub mod settings;
pub mod state;
pub mod sysinfo;
pub mod time;
pub mod tracking;
pub mod util;
pub mod version;

/// `use gb_core::prelude::*;` in feature crates.
pub mod prelude {
    pub use crate::auth::{AuthUser, SyncUser, VaultUser};
    pub use crate::db::{params, RowExt};
    pub use crate::error::{ApiError, ApiResult};
    pub use crate::extract::{lax_bool, opt_lax_bool, JsonBody, OptJsonBody, Q};
    pub use crate::net::ReqInfo;
    pub use crate::state::AppState;
    pub use crate::time::{norm_ts, now_iso};
    pub use crate::{pyjson, util};
    pub use axum::extract::{Path, State};
    pub use axum::response::{IntoResponse, Response};
    pub use axum::routing::{delete, get, post, put};
    pub use axum::{Json, Router};
    pub use rusqlite::OptionalExtension;
    pub use serde::Deserialize;
    pub use serde_json::{json, Map, Value};
}
