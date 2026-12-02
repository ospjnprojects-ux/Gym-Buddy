//! The server's own addresses (SPEC 5): LAN (env GYMBUDDY_HOST_IP or detected, cached 30 s), Tailscale, public
//! (Funnel), tunnel. Detection never runs an external program on a request path (KNOWN_ISSUES K6).
use crate::state::AppState;
use serde_json::{json, Value};
use std::net::{IpAddr, UdpSocket};
use std::time::{Duration, Instant};

fn score(ip: &str) -> i32 {
    if ip.starts_with("169.254.") || ip.starts_with("127.") || ip == "0.0.0.0" {
        return -100;
    }
    if ip.starts_with("192.168.") {
        return 30;
    }
    if ip.starts_with("10.") {
        return 20;
    }
    if let Some(rest) = ip.strip_prefix("172.") {
        if let Some(second) = rest.split('.').next().and_then(|s| s.parse::<u8>().ok()) {
            if (16..=31).contains(&second) {
                return 10;
            }
        }
    }
    1
}

fn detect() -> String {
    // the source address of a UDP "connect" towards a public address: no packet is sent
    let mut cands: Vec<(i32, String)> = Vec::new();
    for target in ["8.8.8.8:80", "192.168.1.1:80", "10.0.0.1:80"] {
        if let Ok(s) = UdpSocket::bind("0.0.0.0:0") {
            if s.connect(target).is_ok() {
                if let Ok(a) = s.local_addr() {
                    if let IpAddr::V4(v4) = a.ip() {
                        let ip = v4.to_string();
                        cands.push((score(&ip), ip));
                    }
                }
            }
        }
        if cands.iter().any(|c| c.0 > 1) {
            break;
        }
    }
    cands.retain(|c| c.0 > 0);
    cands.sort_by_key(|c| std::cmp::Reverse(c.0));
    cands
        .into_iter()
        .next()
        .map(|c| c.1)
        .unwrap_or_else(|| "127.0.0.1".into())
}

impl AppState {
    /// LAN address shown in QR codes and `/api/addresses`.
    pub fn lan_ip(&self) -> String {
        if let Some(ip) = &self.cfg.host_ip {
            return ip.clone();
        }
        {
            let c = self.lan_ip_cache.lock();
            if let Some((t, ip)) = c.as_ref() {
                if t.elapsed() < Duration::from_secs(30) {
                    return ip.clone();
                }
            }
        }
        let ip = detect();
        *self.lan_ip_cache.lock() = Some((Instant::now(), ip.clone()));
        ip
    }

    pub fn lan_url(&self) -> String {
        format!("http://{}:{}", self.lan_ip(), self.cfg.port)
    }

    /// `http://<lan ip>:<port>/`
    pub fn landing_url(&self) -> String {
        format!("{}/", self.lan_url())
    }

    /// `[{kind,url}]`. `private=false` (a proxied request): ONLY the public address.
    pub fn addresses(&self, private: bool) -> Vec<Value> {
        let t = self.tailscale_info();
        let pub_url = self.public_url();
        if pub_url.is_some() {
            self.note_public_seen();
        }
        let mut out = Vec::new();
        if private {
            out.push(json!({"kind": "lan", "url": self.lan_url()}));
            if let Some(u) = t.get("url").and_then(|x| x.as_str()) {
                out.push(json!({"kind": "tailscale", "url": u}));
            }
        }
        if let Some(p) = &pub_url {
            out.push(json!({"kind": "public", "url": p}));
        }
        if let Some(tun) = self.tunnel_url() {
            self.note_public_seen();
            if private {
                out.push(json!({"kind": "tunnel", "url": tun}));
            }
        }
        out
    }

    /// Host names of this server (LAN ip, tailscale ip/name, public, tunnel) for report redaction.
    pub fn own_host_names(&self) -> Vec<String> {
        let mut v = vec![self.lan_ip()];
        let t = self.tailscale_info();
        for k in ["ip", "dns_name"] {
            if let Some(s) = t.get(k).and_then(|x| x.as_str()) {
                if !s.is_empty() {
                    v.push(s.trim_end_matches('.').to_string());
                }
            }
        }
        for u in [self.public_url(), self.tunnel_url()].into_iter().flatten() {
            let host = u
                .split("://")
                .nth(1)
                .unwrap_or(&u)
                .split(['/', ':'])
                .next()
                .unwrap_or("")
                .to_string();
            if !host.is_empty() {
                v.push(host);
            }
        }
        v.retain(|s| !s.is_empty() && s != "127.0.0.1");
        v
    }
}
