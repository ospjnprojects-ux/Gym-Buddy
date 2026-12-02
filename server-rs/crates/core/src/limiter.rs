//! In-memory sliding-window rate limiter (SPEC 14.9): count of hits inside the window,
//! `Retry-After = int(window - age_of_oldest) + 1`. Never persisted; bounded to 20000 keys.
use parking_lot::Mutex;
use std::collections::{HashMap, VecDeque};
use std::time::Instant;

pub struct Limiter {
    inner: Mutex<HashMap<String, (VecDeque<Instant>, f64)>>,
}

impl Default for Limiter {
    fn default() -> Self {
        Self::new()
    }
}

pub const MAX_KEYS: usize = 20000;

fn wait_for(window: f64, age: f64) -> u64 {
    ((window - age).max(0.0)) as u64 + 1
}

impl Limiter {
    pub fn new() -> Self {
        Limiter {
            inner: Mutex::new(HashMap::new()),
        }
    }

    /// Record an attempt. 0 when allowed, else the seconds until a slot frees up (the attempt is NOT recorded).
    pub fn hit(&self, key: &str, limit: usize, window_s: f64) -> u64 {
        let now = Instant::now();
        let mut h = self.inner.lock();
        if h.len() > MAX_KEYS {
            h.retain(|_, (q, w)| {
                q.back()
                    .map(|t| now.duration_since(*t).as_secs_f64() <= *w)
                    .unwrap_or(false)
            });
            if h.len() > MAX_KEYS {
                h.clear();
            }
        }
        let ent = h
            .entry(key.to_string())
            .or_insert_with(|| (VecDeque::new(), window_s));
        ent.1 = window_s;
        let q = &mut ent.0;
        while let Some(t) = q.front() {
            if now.duration_since(*t).as_secs_f64() >= window_s {
                q.pop_front();
            } else {
                break;
            }
        }
        if q.len() >= limit.max(1) {
            let age = q
                .front()
                .map(|t| now.duration_since(*t).as_secs_f64())
                .unwrap_or(0.0);
            return wait_for(window_s, age);
        }
        q.push_back(now);
        0
    }

    /// Like `hit` but records nothing.
    pub fn check(&self, key: &str, limit: usize, window_s: f64) -> u64 {
        let now = Instant::now();
        let h = self.inner.lock();
        let Some((q, _)) = h.get(key) else { return 0 };
        let live: Vec<&Instant> = q
            .iter()
            .filter(|t| now.duration_since(**t).as_secs_f64() < window_s)
            .collect();
        if live.len() >= limit.max(1) {
            let age = now.duration_since(*live[0]).as_secs_f64();
            return wait_for(window_s, age);
        }
        0
    }

    /// Record a hit WITHOUT checking (failure counters).
    pub fn record(&self, key: &str, window_s: f64) {
        let now = Instant::now();
        let mut h = self.inner.lock();
        if h.len() > MAX_KEYS {
            h.clear();
        }
        let ent = h
            .entry(key.to_string())
            .or_insert_with(|| (VecDeque::new(), window_s));
        ent.1 = window_s;
        while let Some(t) = ent.0.front() {
            if now.duration_since(*t).as_secs_f64() >= window_s {
                ent.0.pop_front();
            } else {
                break;
            }
        }
        if ent.0.len() < 10_000 {
            ent.0.push_back(now);
        }
    }

    /// Number of hits inside the window.
    pub fn count(&self, key: &str, window_s: f64) -> usize {
        let now = Instant::now();
        let h = self.inner.lock();
        h.get(key)
            .map(|(q, _)| {
                q.iter()
                    .filter(|t| now.duration_since(**t).as_secs_f64() < window_s)
                    .count()
            })
            .unwrap_or(0)
    }

    pub fn remove(&self, key: &str) {
        self.inner.lock().remove(key);
    }

    pub fn reset(&self) {
        self.inner.lock().clear();
    }
}

/// Named per-IP buckets of the Python server (`main.RATE`): (hits, seconds).
pub fn rate(name: &str) -> (usize, f64) {
    match name {
        "register" => (5, 3600.0),
        "login" => (20, 60.0),
        "sync" => (240, 60.0),
        "products" => (300, 60.0),
        "qr" => (60, 60.0),
        "public" => (300, 60.0),
        "vault" => (600, 60.0),
        _ => (120, 60.0),
    }
}
