//! Client tracking (SPEC 15): in memory, never persisted, bounded.
use crate::time;
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::time::{SystemTime, UNIX_EPOCH};

pub const CLIENT_WINDOW_S: f64 = 300.0;

#[derive(Clone, Debug, Default)]
pub struct Client {
    pub id: String,
    pub kind: String,
    pub username: Option<String>,
    pub ip: String,
    pub user_agent: String,
    pub last_seen: f64,
    pub activity: String,
    pub requests: u64,
    pub app_version: Option<String>,
    pub app_build: Option<i64>,
}

#[derive(Default)]
pub struct Clients {
    inner: Mutex<(HashMap<String, Client>, HashMap<String, f64>)>,
}

pub fn now_f() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

pub fn activity_of(path: &str) -> &'static str {
    if [
        "/api/sync",
        "/api/products",
        "/api/ingredients",
        "/api/dishes_ref",
        "/api/nutrients",
        "/api/food",
    ]
    .iter()
    .any(|p| path.starts_with(p))
    {
        "syncing"
    } else if path.starts_with("/download/") {
        "updating"
    } else if path.starts_with("/api/version") {
        "checking"
    } else if path == "/" || path == "/qr.png" {
        "browsing"
    } else {
        "idle"
    }
}

pub struct Seen<'a> {
    pub path: &'a str,
    pub ip: &'a str,
    pub user_agent: &'a str,
    pub device: &'a str,
    pub build_header: &'a str,
    pub username: Option<String>,
}

impl Clients {
    /// Record one request (callers skip /admin and /control and the loopback health probe).
    pub fn track(&self, s: Seen<'_>) {
        let ua: String = s.user_agent.chars().take(300).collect();
        let dev: String = s.device.trim().chars().take(64).collect();
        let cid = if dev.is_empty() {
            crate::util::sha1_hex(format!("{}|{}", s.ip, ua))[..12].to_string()
        } else {
            dev.clone()
        };
        let kind = if ua.starts_with("GymBuddy/") || !dev.is_empty() {
            "app"
        } else if ua.contains("Mozilla") {
            "browser"
        } else {
            "other"
        };
        let now = now_f();
        let mut g = self.inner.lock();
        let (clients, user_seen) = &mut *g;
        let c = clients.entry(cid.clone()).or_insert_with(|| Client {
            id: cid.clone(),
            ..Default::default()
        });
        if let Some(rest) = ua.strip_prefix("GymBuddy/") {
            let v: String = rest.chars().take_while(|c| !c.is_whitespace()).collect();
            if !v.is_empty() {
                c.app_version = Some(v);
            }
        }
        let hb = s.build_header.trim();
        if (1..=9).contains(&hb.len()) && hb.bytes().all(|b| b.is_ascii_digit()) {
            c.app_build = hb.parse().ok();
        }
        c.kind = kind.into();
        c.ip = s.ip.to_string();
        c.user_agent = ua;
        c.last_seen = now;
        c.activity = activity_of(s.path).into();
        c.requests += 1;
        if let Some(u) = s.username {
            user_seen.insert(u.clone(), now);
            c.username = Some(u);
        }
        if clients.len() > 500 {
            clients.retain(|_, v| now - v.last_seen <= 3600.0);
            if clients.len() > 2000 {
                let mut v: Vec<(String, f64)> = clients
                    .iter()
                    .map(|(k, c)| (k.clone(), c.last_seen))
                    .collect();
                v.sort_by(|a, b| a.1.partial_cmp(&b.1).unwrap_or(std::cmp::Ordering::Equal));
                let drop_n = clients.len() - 1000;
                for (k, _) in v.into_iter().take(drop_n) {
                    clients.remove(&k);
                }
            }
        }
        if user_seen.len() > 5000 {
            user_seen.clear();
        }
    }

    /// A deleted account: drop its username from the client list and the last-seen table.
    pub fn forget_user(&self, username: &str) {
        let mut g = self.inner.lock();
        g.1.remove(username);
        for c in g.0.values_mut() {
            if c.username.as_deref() == Some(username) {
                c.username = None;
            }
        }
    }

    /// When this username was last seen (unix seconds), for `/admin/users.last_seen`.
    pub fn user_seen(&self, username: &str) -> Option<f64> {
        self.inner.lock().1.get(username).copied()
    }

    /// `GET /admin/clients`: seen in the last 300 s, newest first.
    pub fn active(&self) -> Vec<Value> {
        let now = now_f();
        let g = self.inner.lock();
        let mut rows: Vec<&Client> =
            g.0.values()
                .filter(|c| now - c.last_seen <= CLIENT_WINDOW_S)
                .collect();
        rows.sort_by(|a, b| {
            b.last_seen
                .partial_cmp(&a.last_seen)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        rows.iter()
            .map(|c| {
                json!({"id": c.id, "kind": c.kind, "username": c.username, "ip": c.ip, "user_agent": c.user_agent,
                       "last_seen": time::iso_secs(&time::from_unix_f64(c.last_seen)),
                       "activity": if now - c.last_seen < 30.0 { c.activity.as_str() } else { "idle" },
                       "requests": c.requests, "app_version": c.app_version, "app_build": c.app_build})
            })
            .collect()
    }

    pub fn active_count(&self) -> usize {
        let now = now_f();
        self.inner
            .lock()
            .0
            .values()
            .filter(|c| now - c.last_seen <= CLIENT_WINDOW_S)
            .count()
    }

    /// The label runner's "only when idle": a phone synced or downloaded in the last `window_s` seconds.
    pub fn phones_busy(&self, window_s: f64) -> bool {
        let now = now_f();
        self.inner.lock().0.values().any(|c| {
            now - c.last_seen < window_s && (c.activity == "syncing" || c.activity == "updating")
        })
    }
}
