//! gb-loadtest: N concurrent simulated phones against a GymBuddy server (Rust or Python), each on its own
//! keep-alive HTTP/1.1 connection, looping `POST /api/sync` (a few edits + read-back since the last server_time),
//! with an optional read (`GET /api/workouts`) and an optional think time. Prints requests/s and latency
//! percentiles as one JSON line.
//!
//! Usage: gb-loadtest --url http://127.0.0.1:18800 --devices 200 --secs 30 [--users 50] [--think-ms 0]
//!        [--writes 2] [--prefix lt]
//! Accounts are registered from loopback (no per-IP limit), so point it ONLY at a throwaway test server.
#![forbid(unsafe_code)]
use serde_json::{json, Value};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;

struct Conn {
    host: String,
    s: BufReader<TcpStream>,
}

impl Conn {
    async fn open(addr: &str) -> std::io::Result<Conn> {
        let s = TcpStream::connect(addr).await?;
        s.set_nodelay(true)?;
        Ok(Conn {
            host: addr.to_string(),
            s: BufReader::new(s),
        })
    }

    async fn req(
        &mut self,
        method: &str,
        path: &str,
        token: Option<&str>,
        body: Option<&Value>,
    ) -> std::io::Result<(u16, Vec<u8>)> {
        let b = body
            .map(|v| serde_json::to_vec(v).unwrap_or_default())
            .unwrap_or_default();
        let mut h = format!(
            "{method} {path} HTTP/1.1\r\nHost: {}\r\nUser-Agent: GymBuddy/1.2.3 Android\r\nX-GymBuddy-Build: 50\r\n",
            self.host
        );
        if let Some(t) = token {
            h.push_str(&format!("Authorization: Bearer {t}\r\n"));
        }
        if body.is_some() {
            h.push_str(&format!(
                "Content-Type: application/json\r\nContent-Length: {}\r\n",
                b.len()
            ));
        }
        h.push_str("\r\n");
        let mut out = h.into_bytes();
        out.extend_from_slice(&b);
        self.s.get_mut().write_all(&out).await?;
        // read the status line + headers
        let mut head = Vec::with_capacity(512);
        let mut byte = [0u8; 1];
        while !head.ends_with(b"\r\n\r\n") {
            let n = self.s.read(&mut byte).await?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "closed",
                ));
            }
            head.push(byte[0]);
        }
        let text = String::from_utf8_lossy(&head).to_string();
        let status: u16 = text
            .split_whitespace()
            .nth(1)
            .and_then(|s| s.parse().ok())
            .unwrap_or(0);
        let mut len = 0usize;
        for line in text.lines() {
            if let Some((k, v)) = line.split_once(':') {
                if k.eq_ignore_ascii_case("content-length") {
                    len = v.trim().parse().unwrap_or(0);
                }
            }
        }
        let mut body = vec![0u8; len];
        self.s.read_exact(&mut body).await?;
        Ok((status, body))
    }
}

fn arg(args: &[String], name: &str, default: &str) -> String {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1).cloned())
        .unwrap_or_else(|| default.to_string())
}

fn iso_now() -> String {
    // good enough for updated_at: seconds since epoch rendered as a 2026 timestamp is not needed; use a fixed
    // date plus a growing microsecond counter so every write is newer than the previous one
    static C: AtomicU64 = AtomicU64::new(0);
    let n = C.fetch_add(1, Ordering::Relaxed);
    format!(
        "2026-06-01T00:{:02}:{:02}.{:06}Z",
        (n / 60_000_000) % 60,
        (n / 1_000_000) % 60,
        n % 1_000_000
    )
}

#[tokio::main(flavor = "multi_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let url = arg(&args, "--url", "http://127.0.0.1:18800");
    let addr = url
        .trim_start_matches("http://")
        .trim_end_matches('/')
        .to_string();
    let devices: usize = arg(&args, "--devices", "50").parse().unwrap_or(50);
    let users: usize = arg(&args, "--users", &((devices / 4).max(1)).to_string())
        .parse()
        .unwrap_or(1)
        .max(1);
    let secs: u64 = arg(&args, "--secs", "20").parse().unwrap_or(20);
    let think_ms: u64 = arg(&args, "--think-ms", "0").parse().unwrap_or(0);
    let writes: usize = arg(&args, "--writes", "2").parse().unwrap_or(2);
    let prefix = arg(&args, "--prefix", "lt");

    // ---- accounts (sequential: registration runs scrypt on the server)
    let t_reg = Instant::now();
    let mut tokens = Vec::new();
    let mut c = Conn::open(&addr).await.expect("connect");
    for i in 0..users {
        let body = json!({"username": format!("{prefix}{}x{i}", std::process::id() % 1000), "password": "load-test-pw-1", "device_name": "load test"});
        let (st, b) = c
            .req("POST", "/api/auth/register", None, Some(&body))
            .await
            .expect("register");
        if st != 200 {
            eprintln!("register failed: {st} {}", String::from_utf8_lossy(&b));
            std::process::exit(1);
        }
        let v: Value = serde_json::from_slice(&b).unwrap_or(Value::Null);
        tokens.push(v["token"].as_str().unwrap_or("").to_string());
    }
    let reg_s = t_reg.elapsed().as_secs_f64();

    let lat: Arc<parking::Lat> = Arc::new(parking::Lat::default());
    let errors = Arc::new(AtomicU64::new(0));
    let bytes = Arc::new(AtomicU64::new(0));
    let deadline = Instant::now() + Duration::from_secs(secs);
    let mut tasks = Vec::new();
    for d in 0..devices {
        let token = tokens[d % users].clone();
        let (addr, lat, errors, bytes) = (addr.clone(), lat.clone(), errors.clone(), bytes.clone());
        tasks.push(tokio::spawn(async move {
            let mut conn = match Conn::open(&addr).await {
                Ok(c) => c,
                Err(_) => {
                    errors.fetch_add(1, Ordering::Relaxed);
                    return;
                }
            };
            let mut since: Option<String> = None;
            let mut i = 0u64;
            while Instant::now() < deadline {
                let notes: Vec<Value> = (0..writes)
                    .map(|k| json!({"id": format!("n{d}-{}", (i + k as u64) % 20), "title": "load", "body": "x".repeat(200), "updated_at": iso_now()}))
                    .collect();
                let body = json!({"device_id": format!("dev{d}"), "since": since, "notes": notes,
                    "workouts": [{"id": format!("w{d}-{}", i % 10), "name": "Push day", "updated_at": iso_now(),
                                  "exercises": [{"name": "Bench", "category": "weight_training", "reps": 8, "sets": 3, "weight_kg": 60}]}]});
                let t = Instant::now();
                match conn.req("POST", "/api/sync", Some(&token), Some(&body)).await {
                    Ok((200, b)) => {
                        lat.push(t.elapsed());
                        bytes.fetch_add(b.len() as u64, Ordering::Relaxed);
                        let v: Value = serde_json::from_slice(&b).unwrap_or(Value::Null);
                        since = v["server_time"].as_str().map(|s| s.to_string());
                    }
                    Ok(_) => {
                        errors.fetch_add(1, Ordering::Relaxed);
                    }
                    Err(_) => {
                        errors.fetch_add(1, Ordering::Relaxed);
                        match Conn::open(&addr).await {
                            Ok(c) => conn = c,
                            Err(_) => return,
                        }
                    }
                }
                i += 1;
                if think_ms > 0 {
                    tokio::time::sleep(Duration::from_millis(think_ms)).await;
                }
            }
        }));
    }
    let t0 = Instant::now();
    for t in tasks {
        let _ = t.await;
    }
    let el = t0.elapsed().as_secs_f64();
    let mut v = lat.take();
    v.sort_unstable();
    let pct = |p: f64| -> f64 {
        if v.is_empty() {
            return 0.0;
        }
        let i = ((v.len() as f64 - 1.0) * p).round() as usize;
        v[i] as f64 / 1000.0
    };
    let out = json!({"devices": devices, "users": users, "secs": el, "requests": v.len(), "rps": v.len() as f64 / el,
        "p50_ms": pct(0.50), "p95_ms": pct(0.95), "p99_ms": pct(0.99), "max_ms": pct(1.0),
        "errors": errors.load(Ordering::Relaxed), "resp_mb": bytes.load(Ordering::Relaxed) as f64 / 1048576.0,
        "register_s": reg_s, "think_ms": think_ms});
    println!("{out}");
}

mod parking {
    use std::sync::Mutex;
    use std::time::Duration;
    /// Latencies in microseconds.
    #[derive(Default)]
    pub struct Lat(Mutex<Vec<u64>>);
    impl Lat {
        pub fn push(&self, d: Duration) {
            if let Ok(mut g) = self.0.lock() {
                g.push(d.as_micros() as u64);
            }
        }
        pub fn take(&self) -> Vec<u64> {
            self.0
                .lock()
                .map(|mut g| std::mem::take(&mut *g))
                .unwrap_or_default()
        }
    }
}
