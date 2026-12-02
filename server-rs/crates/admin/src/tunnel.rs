//! Cloudflare quick-tunnel manager (port of tunnel.py, SPEC 20).
//!
//! Starts `cloudflared tunnel --no-autoupdate --url http://127.0.0.1:<port>` as a child process that THIS module owns.
//! The pid is kept in `<data>/tunnel.pid` (`{"pid","url","started_at","image"}`, same file as Python so either server
//! can adopt a tunnel the other started) and a process is only ever stopped by that PID, never by image name.
//! cloudflared prints the public address (`https://<words>.trycloudflare.com`) on stderr; it is parsed by a reader
//! thread, kept in memory (`st.set_tunnel_url`) and in the pid file. The address is never logged.
//! A `.py` GYMBUDDY_CLOUDFLARED (test fake) is run with a Python interpreter.
//! Every method here blocks (process spawn / wait): call them from the blocking pool.
use gb_core::prelude::*;
use parking_lot::Mutex;
use regex::Regex;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

pub const START_TIMEOUT_S: u64 = 30;
pub const STOP_WAIT_S: u64 = 5;
#[cfg(windows)]
const NO_WINDOW: u32 = 0x0800_0000;

fn url_re() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(r"(?i)https://([a-z0-9][a-z0-9-]*)\.trycloudflare\.com\b")
            .expect("tunnel url regex")
    })
}

/// First real quick-tunnel address in a line ('api.trycloudflare.com' is cloudflared's own API host).
pub fn parse_url(line: &str) -> Option<String> {
    for c in url_re().captures_iter(line) {
        let name = c.get(1)?.as_str().to_lowercase();
        if name != "api" {
            return Some(format!("https://{name}.trycloudflare.com"));
        }
    }
    None
}

fn iso_secs_f(ts: f64) -> String {
    gb_core::time::iso_secs(&gb_core::time::from_unix_f64(ts))
}

fn hide_window(cmd: &mut Command) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(NO_WINDOW);
    }
    #[cfg(not(windows))]
    let _ = cmd;
}

/// Is this exact pid alive (on Windows: and still the program we started, a reused pid must not match)?
fn pid_alive(pid: u32, image: &str) -> bool {
    #[cfg(windows)]
    {
        let mut cmd = Command::new("tasklist");
        cmd.args(["/FI", &format!("PID eq {pid}"), "/FO", "CSV", "/NH"])
            .stdin(Stdio::null())
            .stderr(Stdio::null());
        hide_window(&mut cmd);
        let Ok(out) = cmd.output() else { return false };
        let text = String::from_utf8_lossy(&out.stdout);
        let needle = format!("\"{pid}\"");
        let Some(line) = text.lines().find(|l| l.contains(&needle)) else {
            return false;
        };
        image.is_empty()
            || line
                .to_lowercase()
                .starts_with(&format!("\"{}\"", image.to_lowercase()))
    }
    #[cfg(not(windows))]
    {
        let _ = image;
        if Path::new("/proc").is_dir() {
            return Path::new(&format!("/proc/{pid}")).exists();
        }
        Command::new("kill")
            .args(["-0", &pid.to_string()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
    }
}

/// Stop exactly this PID (and its children). Never by image name.
fn kill_pid(pid: u32) {
    #[cfg(windows)]
    {
        let mut cmd = Command::new("taskkill");
        cmd.args(["/PID", &pid.to_string(), "/T", "/F"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        hide_window(&mut cmd);
        let _ = cmd.status();
    }
    #[cfg(not(windows))]
    {
        let _ = Command::new("kill")
            .args(["-9", &pid.to_string()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }
}

/// The Python interpreter for a `.py` fake: `<repo>/server/.venv` python when present, else `python` / `python3`.
fn python_exe(st: &AppState) -> PathBuf {
    if let Some(root) = &st.cfg.repo_root {
        let venv = root.join("server").join(".venv");
        for p in [
            venv.join("Scripts").join("python.exe"),
            venv.join("bin").join("python3"),
            venv.join("bin").join("python"),
        ] {
            if p.is_file() {
                return p;
            }
        }
    }
    for name in ["python", "python3"] {
        if let Some(p) = which(name) {
            return p;
        }
    }
    PathBuf::from("python")
}

/// Search PATH for a program (with `.exe` on Windows).
pub(crate) fn which(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path) {
        for cand in [dir.join(name), dir.join(format!("{name}.exe"))] {
            if cand.is_file() {
                return Some(cand);
            }
        }
    }
    None
}

struct TState {
    child: Option<Child>,
    adopted_pid: Option<u32>,
    state: &'static str,
    url: Option<String>,
    started_at: Option<f64>,
    started_mono: Instant,
    error: Option<String>,
    image: String,
    gen: u64,
    last_alive_check: Option<(Instant, bool)>,
}

pub struct Tunnel {
    s: Mutex<TState>,
}

impl Tunnel {
    pub fn new() -> Tunnel {
        Tunnel {
            s: Mutex::new(TState {
                child: None,
                adopted_pid: None,
                state: "stopped",
                url: None,
                started_at: None,
                started_mono: Instant::now(),
                error: None,
                image: String::new(),
                gen: 0,
                last_alive_check: None,
            }),
        }
    }

    fn pid_file(st: &AppState) -> PathBuf {
        st.cfg.data.join("tunnel.pid")
    }

    fn write_pid(st: &AppState, s: &TState, pid: u32) {
        let _ = std::fs::create_dir_all(&st.cfg.data);
        let v = json!({"pid": pid, "url": s.url, "started_at": s.started_at, "image": s.image});
        let _ = std::fs::write(Self::pid_file(st), pyjson::dumps(&v));
    }

    fn clear_pid(st: &AppState) {
        let _ = std::fs::remove_file(Self::pid_file(st));
    }

    fn installed(st: &AppState) -> bool {
        st.cfg.cloudflared.is_file()
    }

    /// Keep `st.tunnel_url` (addresses, QR, registration default) in step with the state.
    fn sync(st: &AppState, s: &TState) {
        let want = if s.state == "running" {
            s.url.clone()
        } else {
            None
        };
        if st.tunnel_url() != want {
            st.set_tunnel_url(want);
        }
    }

    /// After a server restart: pick up a tunnel we started earlier, if that exact pid is still alive.
    fn adopt(st: &AppState, s: &mut TState) {
        let pf = Self::pid_file(st);
        if s.state != "stopped" || s.child.is_some() || !pf.is_file() {
            return;
        }
        let parsed = gb_core::util::read_json_object(&pf).and_then(|d| {
            let pid = d
                .get("pid")
                .and_then(|x| x.as_i64())
                .filter(|p| *p > 0 && *p <= u32::MAX as i64)? as u32;
            let url = d.get("url").and_then(|x| x.as_str()).map(|x| x.to_string());
            let image = d
                .get("image")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .to_string();
            let started = d.get("started_at").and_then(|x| x.as_f64());
            Some((pid, url, image, started))
        });
        let Some((pid, url, image, started)) = parsed else {
            Self::clear_pid(st);
            return;
        };
        match url {
            Some(u) if parse_url(&u).as_deref() == Some(u.as_str()) && pid_alive(pid, &image) => {
                s.adopted_pid = Some(pid);
                s.url = Some(u);
                s.state = "running";
                s.image = image;
                s.started_at = started;
                s.last_alive_check = Some((Instant::now(), true));
            }
            _ => Self::clear_pid(st),
        }
    }

    fn refresh(st: &AppState, s: &mut TState) {
        if let Some(child) = s.child.as_mut() {
            match child.try_wait() {
                Ok(Some(code)) => {
                    s.child = None;
                    s.url = None;
                    Self::clear_pid(st);
                    if s.state != "stopped" {
                        s.state = "error";
                        if s.error.is_none() {
                            let c = code
                                .code()
                                .map(|c| c.to_string())
                                .unwrap_or_else(|| "None".into());
                            s.error = Some(format!(
                                "The tunnel program stopped on its own (exit code {c})."
                            ));
                        }
                    }
                }
                Ok(None) => {
                    if s.state == "starting"
                        && s.started_mono.elapsed() > Duration::from_secs(START_TIMEOUT_S)
                    {
                        Self::terminate_owned(st, s);
                        s.state = "error";
                        s.error = Some(format!(
                            "The tunnel did not give an address within {START_TIMEOUT_S} seconds. Check the internet \
                             connection and try again."
                        ));
                    }
                }
                Err(_) => {}
            }
        } else if let Some(pid) = s.adopted_pid {
            // the liveness check runs a program on Windows: at most every 5 s
            let alive = match s.last_alive_check {
                Some((t, a)) if t.elapsed() < Duration::from_secs(5) => a,
                _ => {
                    let a = pid_alive(pid, &s.image);
                    s.last_alive_check = Some((Instant::now(), a));
                    a
                }
            };
            if !alive {
                s.adopted_pid = None;
                s.url = None;
                s.state = "error";
                s.error = Some("The tunnel program stopped on its own.".into());
                Self::clear_pid(st);
            }
        }
        Self::sync(st, s);
    }

    fn view(st: &AppState, s: &TState) -> Value {
        let live = s.state == "starting" || s.state == "running";
        json!({
            "installed": Self::installed(st),
            "state": s.state,
            "url": if s.state == "running" { s.url.clone() } else { None },
            "started_at": if live { s.started_at.map(iso_secs_f) } else { None },
            "error": if s.state == "error" { s.error.clone() } else { None },
        })
    }

    /// `GET /admin/tunnel`
    pub fn status(&self, st: &AppState) -> Value {
        let mut s = self.s.lock();
        Self::adopt(st, &mut s);
        Self::refresh(st, &mut s);
        Self::view(st, &s)
    }

    /// The current state name without side effects (activity view).
    pub fn state_name(&self) -> &'static str {
        self.s.lock().state
    }

    /// `POST /admin/tunnel/start` (idempotent).
    pub fn start(self: &Arc<Self>, st: &AppState) -> Value {
        let mut s = self.s.lock();
        Self::adopt(st, &mut s);
        Self::refresh(st, &mut s);
        if s.state == "starting" || s.state == "running" {
            return Self::view(st, &s);
        }
        s.url = None;
        s.error = None;
        let exe = st.cfg.cloudflared.clone();
        if !exe.is_file() {
            s.state = "error";
            let default = match &st.cfg.repo_root {
                Some(r) => r
                    .join("tools")
                    .join("cloudflared")
                    .join("cloudflared.exe")
                    .display()
                    .to_string(),
                None => "tools\\cloudflared\\cloudflared.exe".to_string(),
            };
            s.error = Some(format!(
                "cloudflared.exe is not installed. Put it at {default} (download cloudflared-windows-amd64.exe from \
                 Cloudflare and rename it)."
            ));
            Self::sync(st, &s);
            return Self::view(st, &s);
        }
        let is_py = exe
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| e.eq_ignore_ascii_case("py"))
            .unwrap_or(false);
        let program = if is_py { python_exe(st) } else { exe.clone() };
        let mut cmd = Command::new(&program);
        if is_py {
            cmd.arg(&exe);
        }
        cmd.args([
            "tunnel",
            "--no-autoupdate",
            "--url",
            &format!("http://127.0.0.1:{}", st.cfg.port),
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            cmd.creation_flags(NO_WINDOW | 0x0000_0200); // NO_WINDOW | NEW_PROCESS_GROUP
        }
        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => {
                s.state = "error";
                s.error = Some(format!("The tunnel program could not be started: {e}"));
                Self::sync(st, &s);
                return Self::view(st, &s);
            }
        };
        s.gen += 1;
        let gen = s.gen;
        s.image = Path::new(&program)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let pid = child.id();
        let stderr = child.stderr.take();
        s.child = Some(child);
        s.adopted_pid = None;
        s.state = "starting";
        s.started_at = Some(gb_core::tracking::now_f());
        s.started_mono = Instant::now();
        Self::write_pid(st, &s, pid);
        if let Some(err) = stderr {
            let me = self.clone();
            let st2 = st.clone();
            let _ = std::thread::Builder::new()
                .name("tunnel-stderr".into())
                .spawn(move || me.read_stderr(st2, err, gen, pid));
        }
        st.logbook
            .emit("INFO", "tunnel", &format!("tunnel starting (pid {pid})")); // never the address
        Self::sync(st, &s);
        Self::view(st, &s)
    }

    fn read_stderr(&self, st: AppState, err: std::process::ChildStderr, gen: u64, pid: u32) {
        let mut r = BufReader::new(err);
        let mut buf = Vec::with_capacity(512);
        loop {
            buf.clear();
            match r.read_until(b'\n', &mut buf) {
                Ok(0) | Err(_) => break,
                Ok(_) => {}
            }
            let mut s = self.s.lock();
            if s.gen != gen {
                return; // a newer run (or a stop): drop the pipe
            }
            if s.state == "starting" {
                if let Some(url) = parse_url(&String::from_utf8_lossy(&buf)) {
                    if s.child.as_ref().map(|c| c.id()) == Some(pid) {
                        s.url = Some(url);
                        s.state = "running";
                        Self::write_pid(&st, &s, pid);
                        Self::sync(&st, &s);
                        drop(s);
                        st.logbook.emit("INFO", "tunnel", "tunnel is running");
                    }
                }
            }
        }
        // end of stderr: the program is (about to be) gone; note it without waiting for a status call
        for _ in 0..30 {
            {
                let mut s = self.s.lock();
                if s.gen != gen {
                    return;
                }
                Self::refresh(&st, &mut s);
                if s.child.is_none() {
                    return;
                }
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    fn terminate_owned(st: &AppState, s: &mut TState) {
        if let Some(mut child) = s.child.take() {
            let pid = child.id();
            if !matches!(child.try_wait(), Ok(Some(_))) {
                #[cfg(windows)]
                kill_pid(pid); // the whole tree of THIS pid (a .py fake runs under a launcher)
                let _ = child.kill(); // by handle = by PID
                let end = Instant::now() + Duration::from_secs(STOP_WAIT_S);
                while Instant::now() < end {
                    if !matches!(child.try_wait(), Ok(None)) {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
                #[cfg(not(windows))]
                if matches!(child.try_wait(), Ok(None)) {
                    kill_pid(pid);
                    let _ = child.wait();
                }
            }
            #[cfg(not(windows))]
            let _ = pid;
        } else if let Some(pid) = s.adopted_pid {
            kill_pid(pid);
        }
        s.adopted_pid = None;
        s.url = None;
        Self::clear_pid(st);
    }

    /// `POST /admin/tunnel/stop` (also at shutdown).
    pub fn stop(&self, st: &AppState) -> Value {
        let mut s = self.s.lock();
        Self::adopt(st, &mut s);
        s.gen += 1;
        Self::terminate_owned(st, &mut s);
        s.state = "stopped";
        s.error = None;
        s.started_at = None;
        Self::sync(st, &s);
        drop(s);
        st.logbook.emit("INFO", "tunnel", "tunnel stopped");
        self.status(st)
    }
}

/// At start: adopt a tunnel this data folder's server started earlier (still alive by its exact pid).
pub fn start_background(st: &AppState) {
    let a = crate::ast(st);
    let st2 = st.clone();
    let _ = std::thread::Builder::new()
        .name("tunnel-adopt".into())
        .spawn(move || {
            let _ = a.tunnel.status(&st2);
        });
}

// ------------------------------------------------------------------------------------------------- routes
pub async fn status(st: &AppState) -> ApiResult<Value> {
    let a = crate::ast(st);
    let st2 = st.clone();
    Ok(tokio::task::spawn_blocking(move || a.tunnel.status(&st2)).await?)
}

pub async fn start(st: &AppState) -> ApiResult<Value> {
    let a = crate::ast(st);
    let st2 = st.clone();
    Ok(tokio::task::spawn_blocking(move || a.tunnel.start(&st2)).await?)
}

pub async fn stop(st: &AppState) -> ApiResult<Value> {
    let a = crate::ast(st);
    let st2 = st.clone();
    Ok(tokio::task::spawn_blocking(move || a.tunnel.stop(&st2)).await?)
}

#[cfg(test)]
mod tests {
    use super::parse_url;
    #[test]
    fn urls() {
        assert_eq!(parse_url("ERR https://api.trycloudflare.com/tunnel"), None);
        assert_eq!(
            parse_url("INF |  https://Fake-Words.trycloudflare.com  |").as_deref(),
            Some("https://fake-words.trycloudflare.com")
        );
    }
}
