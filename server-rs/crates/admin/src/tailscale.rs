//! Optional Tailscale detection (port of tailscale.py; SPEC 20 [IMPL]). Runs ONLY on a background thread and writes
//! `st.tailscale` (`{installed,state,ip,dns_name,url,name_url,funnel{active,url}}`); never on a request path
//! (KNOWN_ISSUES K6). Absent Tailscale is fine (`not_installed`).
use gb_core::prelude::*;
use regex::Regex;
use std::io::Read;
use std::net::Ipv4Addr;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

const TIMEOUT: Duration = Duration::from_secs(3);
const REFRESH: Duration = Duration::from_secs(30);

fn find_exe() -> Option<PathBuf> {
    if let Some(p) = crate::tunnel::which("tailscale") {
        return Some(p);
    }
    if cfg!(windows) {
        for d in [
            "C:\\Program Files\\Tailscale",
            "C:\\Program Files (x86)\\Tailscale",
        ] {
            let p = PathBuf::from(d).join("tailscale.exe");
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

/// Run a program with a timeout; its stdout (lossy UTF-8), None on failure/timeout.
fn run(program: &std::path::Path, args: &[&str]) -> Option<String> {
    let mut cmd = Command::new(program);
    cmd.args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    let mut child = cmd.spawn().ok()?;
    let mut out = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut b = Vec::new();
        let _ = out.read_to_end(&mut b);
        b
    });
    let end = Instant::now() + TIMEOUT;
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < end => std::thread::sleep(Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
    reader
        .join()
        .ok()
        .map(|b| String::from_utf8_lossy(&b).into_owned())
}

fn is_ts_ip(s: &str) -> bool {
    match s.parse::<Ipv4Addr>() {
        Ok(a) => {
            let o = a.octets();
            o[0] == 100 && (64..=127).contains(&o[1])
        }
        Err(_) => false,
    }
}

fn first_ts_ip(v: Option<&Value>) -> Option<String> {
    match v? {
        Value::String(s) if is_ts_ip(s) => Some(s.clone()),
        Value::Array(a) => a
            .iter()
            .filter_map(|x| x.as_str())
            .find(|x| is_ts_ip(x))
            .map(|x| x.to_string()),
        _ => None,
    }
}

fn result(
    installed: bool,
    state: &str,
    ip: Option<String>,
    dns: Option<String>,
) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("installed".into(), json!(installed));
    m.insert("state".into(), json!(state));
    m.insert("ip".into(), json!(ip));
    m.insert("dns_name".into(), json!(dns));
    m
}

fn parse_status(text: &str) -> Option<Map<String, Value>> {
    let d: Value = serde_json::from_str(text).ok()?;
    let d = d.as_object()?;
    let bs = d.get("BackendState")?.as_str()?.trim().to_lowercase();
    let me = d.get("Self").and_then(|x| x.as_object());
    let ip = first_ts_ip(me.and_then(|m| m.get("TailscaleIPs")))
        .or_else(|| first_ts_ip(d.get("TailscaleIPs")));
    let dns = me
        .and_then(|m| m.get("DNSName"))
        .and_then(|x| x.as_str())
        .map(|s| s.trim().trim_end_matches('.').to_string())
        .filter(|s| !s.is_empty());
    Some(match bs.as_str() {
        "running" => {
            let state = if ip.is_some() { "running" } else { "unknown" };
            result(true, state, ip, dns)
        }
        "needslogin" | "needsmachineauth" => result(true, "needs_login", None, None),
        "stopped" | "nostate" => result(true, "stopped", None, None),
        _ => result(true, "unknown", None, None),
    })
}

fn ipconfig_ip(text: &str, need_name: bool) -> Option<String> {
    static R: OnceLock<Regex> = OnceLock::new();
    let re = R.get_or_init(|| Regex::new(r"\b(\d{1,3}(?:\.\d{1,3}){3})\b").expect("ip regex"));
    let mut section = String::new();
    for line in text.lines() {
        if !line.is_empty() && !line.starts_with(char::is_whitespace) {
            section = line.to_lowercase();
            continue;
        }
        if need_name && !section.contains("tailscale") {
            continue;
        }
        let l = line.to_lowercase();
        if l.contains("ipv4") || l.contains("ip address") {
            for c in re.captures_iter(line) {
                if is_ts_ip(&c[1]) {
                    return Some(c[1].to_string());
                }
            }
        }
    }
    None
}

fn detect(exe: Option<&PathBuf>) -> Map<String, Value> {
    let mut out = None;
    if let Some(e) = exe {
        out = run(e, &["status", "--json"]).and_then(|t| parse_status(&t));
        if let Some(o) = &out {
            if o.get("state").and_then(|x| x.as_str()) != Some("unknown") {
                return o.clone();
            }
        }
    }
    let ip = if cfg!(windows) {
        run(std::path::Path::new("ipconfig"), &[]).and_then(|t| ipconfig_ip(&t, exe.is_none()))
    } else {
        None
    };
    if let Some(ip) = ip {
        let dns = out
            .as_ref()
            .and_then(|o| o.get("dns_name"))
            .and_then(|x| x.as_str())
            .map(|s| s.to_string());
        return result(true, "running", Some(ip), dns);
    }
    if let Some(o) = out {
        return o;
    }
    if exe.is_some() {
        result(true, "unknown", None, None)
    } else {
        result(false, "not_installed", None, None)
    }
}

fn funnel_result(active: bool, url: Option<String>) -> Value {
    json!({"active": active && url.is_some(), "url": if active { url } else { None }})
}

fn funnel_url_ok(url: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(r"^https://[a-z0-9][a-z0-9.-]{0,200}\.ts\.net(?::\d{1,5})?$")
            .expect("funnel regex")
    })
    .is_match(url)
}

fn hostport_url(hp: &str) -> Option<String> {
    let hp = hp.trim().trim_end_matches('.').to_lowercase();
    let (host, port) = hp.rsplit_once(':')?;
    if host.is_empty() || port.is_empty() || !port.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let url = if port == "443" {
        format!("https://{host}")
    } else {
        format!("https://{host}:{port}")
    };
    funnel_url_ok(&url).then_some(url)
}

fn proxies_port(text: &str, port: u16) -> bool {
    ["127.0.0.1", "localhost", "[::1]"].iter().any(|h| {
        let needle = format!("{h}:{port}");
        text.match_indices(&needle).any(|(i, _)| {
            let rest = &text[i + needle.len()..];
            rest.is_empty() || rest.starts_with('/') || rest.starts_with(char::is_whitespace)
        })
    })
}

fn parse_serve_json(text: &str, port: u16) -> Option<Value> {
    let d: Value = serde_json::from_str(text).ok()?;
    let d = d.as_object()?;
    let web = d.get("Web").and_then(|x| x.as_object());
    if let Some(allow) = d.get("AllowFunnel").and_then(|x| x.as_object()) {
        for (hp, on) in allow {
            if on != &Value::Bool(true) {
                continue;
            }
            let Some(url) = hostport_url(hp) else {
                continue;
            };
            let handlers = web
                .and_then(|w| w.get(hp))
                .and_then(|e| e.get("Handlers"))
                .and_then(|h| h.as_object());
            let ok = handlers
                .map(|h| {
                    h.values().any(|v| {
                        v.get("Proxy")
                            .and_then(|p| p.as_str())
                            .map(|p| proxies_port(p, port))
                            .unwrap_or(false)
                    })
                })
                .unwrap_or(false);
            if ok {
                return Some(funnel_result(true, Some(url)));
            }
        }
    }
    Some(funnel_result(false, None))
}

fn parse_funnel_text(text: &str, port: u16) -> Value {
    static R: OnceLock<Regex> = OnceLock::new();
    let re = R.get_or_init(|| {
        Regex::new(r"^https://[A-Za-z0-9][A-Za-z0-9.-]{0,200}\.ts\.net(?::\d{1,5})?")
            .expect("ts url")
    });
    let mut cur: Option<String> = None;
    let mut ok = false;
    for raw in text.lines() {
        let line = raw.trim();
        if line.starts_with('#') {
            continue;
        }
        if let Some(m) = re.find(line) {
            cur = Some(m.as_str().to_lowercase());
            ok = line.to_lowercase().contains("funnel on");
            continue;
        }
        if cur.is_some() && ok && line.to_lowercase().contains("proxy") && proxies_port(line, port)
        {
            return funnel_result(true, cur);
        }
    }
    funnel_result(false, None)
}

fn detect_funnel(exe: &std::path::Path, port: u16) -> Value {
    if let Some(r) =
        run(exe, &["serve", "status", "--json"]).and_then(|t| parse_serve_json(&t, port))
    {
        if r["active"] == json!(true) {
            return r;
        }
    }
    match run(exe, &["funnel", "status"]) {
        Some(t) => parse_funnel_text(&t, port),
        None => funnel_result(false, None),
    }
}

/// detect() plus the URLs (Python `tailscale.info`).
pub fn info(port: u16) -> Value {
    let exe = find_exe();
    let mut d = detect(exe.as_ref());
    let state = d
        .get("state")
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string();
    let ip = d.get("ip").and_then(|x| x.as_str()).map(|s| s.to_string());
    let dns = d
        .get("dns_name")
        .and_then(|x| x.as_str())
        .map(|s| s.to_string());
    let running = state == "running" && ip.is_some();
    d.insert(
        "url".into(),
        json!(if running {
            ip.as_ref().map(|i| format!("http://{i}:{port}"))
        } else {
            None
        }),
    );
    d.insert(
        "name_url".into(),
        json!(if running {
            dns.map(|n| format!("http://{n}:{port}"))
        } else {
            None
        }),
    );
    let installed = d.get("installed") == Some(&Value::Bool(true));
    let funnel = match (&exe, installed && state == "running") {
        (Some(e), true) => detect_funnel(e, port),
        _ => funnel_result(false, None),
    };
    d.insert("funnel".into(), funnel);
    Value::Object(d)
}

/// Background refresh into `st.tailscale` (first run at once, then every 30 s, stops at shutdown).
pub fn start_refresh(st: &AppState) {
    let st = st.clone();
    let _ = std::thread::Builder::new()
        .name("tailscale".into())
        .spawn(move || loop {
            let v = info(st.cfg.port);
            *st.tailscale.write() = v;
            let end = Instant::now() + REFRESH;
            while Instant::now() < end {
                if st.is_shutting_down() {
                    return;
                }
                std::thread::sleep(Duration::from_millis(500));
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn status_json() {
        let t = r#"{"BackendState":"Running","Self":{"TailscaleIPs":["100.100.1.2","fd7a::1"],"DNSName":"box.tail.ts.net."}}"#;
        let r = parse_status(t).unwrap();
        assert_eq!(r["state"], "running");
        assert_eq!(r["ip"], "100.100.1.2");
        assert_eq!(r["dns_name"], "box.tail.ts.net");
        assert!(!is_ts_ip("100.128.0.1"));
        assert_eq!(
            hostport_url("box.tail.ts.net:443").as_deref(),
            Some("https://box.tail.ts.net")
        );
        assert!(proxies_port("http://127.0.0.1:8000", 8000));
        assert!(!proxies_port("http://127.0.0.1:80001", 8000));
    }
}
