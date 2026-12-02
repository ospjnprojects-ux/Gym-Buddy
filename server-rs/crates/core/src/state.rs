//! Shared application state. Cheap to clone (one Arc). Feature crates keep their own state in `ext`
//! (a type map) and register callbacks in `hooks`.
use crate::config::Config;
use crate::db::Db;
use crate::limiter::Limiter;
use crate::logbook::Logbook;
use crate::time::{self, Ts};
use crate::tracking::Clients;
use crate::version::VersionCache;
use parking_lot::{Mutex, RwLock};
use serde_json::Value;
use std::any::{Any, TypeId};
use std::collections::HashMap;
use std::ops::Deref;
use std::sync::{Arc, OnceLock};
use std::time::Instant;

pub type PhotoHook = Box<dyn Fn(&AppState, &str, &str) + Send + Sync>;

/// Callbacks between crates that must not depend on each other.
#[derive(Default)]
pub struct Hooks {
    /// A phone/admin product photo was stored: (barcode, role). Set by the labels crate (auto_queue).
    pub photo_stored: OnceLock<PhotoHook>,
}

pub struct Inner {
    pub cfg: Config,
    pub db: Arc<Db>,
    pub limiter: Limiter,
    pub settings_lock: Mutex<()>,
    pub version_cache: Mutex<VersionCache>,
    pub clients: Clients,
    pub logbook: Arc<Logbook>,
    /// The running tunnel's public URL (set by the tunnel manager in gb-admin).
    pub tunnel: RwLock<Option<String>>,
    /// Tailscale status `{installed,state,ip,dns_name,url,name_url,funnel}` (refreshed in the background, never
    /// on a request path; KNOWN_ISSUES K6).
    pub tailscale: RwLock<Value>,
    pub touch_times: Mutex<HashMap<String, Instant>>,
    pub started: Instant,
    pub started_wall: Ts,
    pub lan_ip_cache: Mutex<Option<(Instant, String)>>,
    pub hooks: Hooks,
    ext: RwLock<HashMap<TypeId, Arc<dyn Any + Send + Sync>>>,
    shutdown_tx: tokio::sync::watch::Sender<bool>,
}

#[derive(Clone)]
pub struct AppState(pub Arc<Inner>);

impl Deref for AppState {
    type Target = Inner;
    fn deref(&self) -> &Inner {
        &self.0
    }
}

pub fn tailscale_absent() -> Value {
    serde_json::json!({"installed": false, "state": "absent", "ip": null, "dns_name": null, "url": null,
                       "name_url": null, "funnel": {"active": false, "url": null}})
}

impl AppState {
    pub fn new(cfg: Config, db: Arc<Db>, logbook: Arc<Logbook>) -> AppState {
        let (tx, _rx) = tokio::sync::watch::channel(false);
        AppState(Arc::new(Inner {
            cfg,
            db,
            limiter: Limiter::new(),
            settings_lock: Mutex::new(()),
            version_cache: Mutex::new(VersionCache::default()),
            clients: Clients::default(),
            logbook,
            tunnel: RwLock::new(None),
            tailscale: RwLock::new(tailscale_absent()),
            touch_times: Mutex::new(HashMap::new()),
            started: Instant::now(),
            started_wall: time::now(),
            lan_ip_cache: Mutex::new(None),
            hooks: Hooks::default(),
            ext: RwLock::new(HashMap::new()),
            shutdown_tx: tx,
        }))
    }

    /// Store a crate-private state object (one per type).
    pub fn ext_set<T: Any + Send + Sync>(&self, v: Arc<T>) {
        self.ext.write().insert(TypeId::of::<T>(), v);
    }

    /// Fetch a crate-private state object.
    pub fn ext_get<T: Any + Send + Sync>(&self) -> Option<Arc<T>> {
        let g = self.ext.read();
        g.get(&TypeId::of::<T>())
            .cloned()
            .and_then(|a| a.downcast::<T>().ok())
    }

    /// The tunnel's public URL while it runs.
    pub fn tunnel_url(&self) -> Option<String> {
        self.tunnel.read().clone()
    }

    pub fn set_tunnel_url(&self, url: Option<String>) {
        *self.tunnel.write() = url;
    }

    /// Tailscale Funnel public URL when active.
    pub fn public_url(&self) -> Option<String> {
        let t = self.tailscale.read();
        let f = t.get("funnel")?;
        if f.get("active").and_then(|x| x.as_bool()).unwrap_or(false) {
            f.get("url").and_then(|x| x.as_str()).map(|s| s.to_string())
        } else {
            None
        }
    }

    pub fn tailscale_info(&self) -> Value {
        self.tailscale.read().clone()
    }

    /// Ask the server to stop gracefully (answers in flight finish; hard exit after 8 s).
    pub fn request_shutdown(&self) {
        let _ = self.shutdown_tx.send(true);
    }

    pub fn shutdown_rx(&self) -> tokio::sync::watch::Receiver<bool> {
        self.shutdown_tx.subscribe()
    }

    pub fn is_shutting_down(&self) -> bool {
        *self.shutdown_tx.borrow()
    }

    pub fn uptime_s(&self) -> u64 {
        self.started.elapsed().as_secs()
    }

    /// The admin token file contents (stripped), "" when missing.
    pub fn admin_token(&self) -> String {
        crate::util::read_text_sig(&self.cfg.admin_token_path())
            .map(|s| s.trim().to_string())
            .unwrap_or_default()
    }

    /// Fire the photo hook (labels auto_queue) if registered.
    pub fn photo_stored(&self, barcode: &str, role: &str) {
        if let Some(h) = self.hooks.photo_stored.get() {
            h(self, barcode, role);
        }
    }
}
