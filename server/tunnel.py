"""Cloudflare quick-tunnel manager (v0.14).

Starts/stops `cloudflared tunnel --no-autoupdate --url http://127.0.0.1:<port>` as a child process that THIS
module owns. The pid is kept in <data>/tunnel.pid and a process is only ever stopped by that PID, never by
image name. cloudflared prints the public address (https://<words>.trycloudflare.com) on stderr; it is parsed
here, kept in memory and in the pid file (so a restarted server can adopt a tunnel that is still running).
The address is never written to the log. Admin routes stay blocked through the tunnel (cloudflared adds proxy
headers, see admin.denied).

Env GYMBUDDY_CLOUDFLARED overrides the exe path (tests point it at a fake script; a .py path is run with the
current Python)."""
import json
import logging
import os
import re
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Optional

import mcp_tools as T

log = logging.getLogger("gymbuddy")

DEFAULT_EXE = T.BASE.parent / "tools" / "cloudflared" / "cloudflared.exe"
URL_RE = re.compile(r"https://([a-z0-9][a-z0-9-]*)\.trycloudflare\.com\b", re.I)
START_TIMEOUT_S = 30.0  # no address after this long -> error "no URL yet"
STOP_WAIT_S = 5.0


def exe_path() -> Path:
    return Path(os.environ.get("GYMBUDDY_CLOUDFLARED") or DEFAULT_EXE)


def parse_url(line: str) -> Optional[str]:
    """First real quick-tunnel address in a line, or None. 'api.trycloudflare.com' is cloudflared's own API
    host (it shows up in error lines) and is not a tunnel address."""
    for m in URL_RE.finditer(line or ""):
        if m.group(1).lower() != "api":
            return "https://" + m.group(1).lower() + ".trycloudflare.com"
    return None


def _iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def _pid_alive(pid: int, image: str = "") -> bool:
    """Is this exact pid alive (and, on Windows, still the program we started: a reused pid must not match)?"""
    if os.name == "nt":
        r = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"],
                           capture_output=True, text=True, creationflags=0x08000000)
        line = next((ln for ln in r.stdout.splitlines() if f'"{pid}"' in ln), "")
        return bool(line) and (not image or line.lower().startswith(f'"{image.lower()}"'))
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def _kill_pid(pid: int) -> None:
    """Stop exactly this PID (and its children). Never by image name."""
    if os.name == "nt":
        subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True, creationflags=0x08000000)
    else:
        try:
            os.kill(pid, 9)
        except OSError:
            pass


class TunnelManager:
    def __init__(self, clock: Callable[[], float] = time.monotonic):
        self._clock = clock
        self._lock = threading.RLock()
        self._proc: Optional[subprocess.Popen] = None
        self._adopted_pid: Optional[int] = None
        self._state = "stopped"
        self._url: Optional[str] = None
        self._started_at: Optional[float] = None  # wall clock, for display
        self._started_mono = 0.0
        self._error: Optional[str] = None
        self._port = 8000
        self._image = ""  # file name of the program behind the pid (guards against pid reuse)
        self._gen = 0  # bumps on every start so a stale reader thread cannot touch a newer run

    # ------------------------------------------------------------ files
    @property
    def pid_file(self) -> Path:
        return T.DATA / "tunnel.pid"

    def _write_pid(self, pid: int) -> None:
        try:
            T.DATA.mkdir(parents=True, exist_ok=True)
            self.pid_file.write_text(json.dumps({"pid": pid, "url": self._url, "started_at": self._started_at,
                                                 "image": self._image}), encoding="utf-8")
        except OSError:
            pass

    def _clear_pid(self) -> None:
        try:
            self.pid_file.unlink()
        except OSError:
            pass

    # ------------------------------------------------------------ state
    def installed(self) -> bool:
        return exe_path().is_file()

    def _owned_pid(self) -> Optional[int]:
        if self._proc is not None:
            return self._proc.pid
        return self._adopted_pid

    def _adopt(self) -> None:
        """After a server restart: pick up a tunnel we started earlier, if that exact pid is still alive."""
        if self._state != "stopped" or self._proc is not None or not self.pid_file.is_file():
            return
        try:
            d = json.loads(self.pid_file.read_text(encoding="utf-8"))
            pid, url, image = int(d["pid"]), d.get("url"), str(d.get("image") or "")
        except (OSError, ValueError, KeyError, TypeError):
            self._clear_pid()
            return
        if url and parse_url(url) == url and _pid_alive(pid, image):
            self._adopted_pid, self._url, self._state, self._image = pid, url, "running", image
            self._started_at = d.get("started_at")
        else:
            self._clear_pid()

    def _refresh(self) -> None:
        if self._proc is not None:
            code = self._proc.poll()
            if code is not None:
                self._proc = None
                self._url = None
                self._clear_pid()
                if self._state != "stopped":
                    self._state = "error"
                    self._error = (self._error or f"The tunnel program stopped on its own (exit code {code}).")
            elif self._state == "starting" and self._clock() - self._started_mono > START_TIMEOUT_S:
                self._terminate_owned()
                self._state = "error"
                self._error = ("The tunnel did not give an address within "
                               f"{int(START_TIMEOUT_S)} seconds. Check the internet connection and try again.")
        elif self._adopted_pid is not None and not _pid_alive(self._adopted_pid, self._image):
            self._adopted_pid, self._url, self._state = None, None, "error"
            self._error = "The tunnel program stopped on its own."
            self._clear_pid()

    def status(self) -> dict:
        with self._lock:
            self._adopt()
            self._refresh()
            return {"installed": self.installed(), "state": self._state,
                    "url": self._url if self._state == "running" else None,
                    "started_at": _iso(self._started_at)
                    if self._started_at and self._state in ("starting", "running") else None,
                    "error": self._error if self._state == "error" else None}

    def running_url(self) -> Optional[str]:
        s = self.status()
        return s["url"] if s["state"] == "running" else None

    # ------------------------------------------------------------ actions
    def start(self, port: int) -> dict:
        with self._lock:
            self._adopt()
            self._refresh()
            if self._state in ("starting", "running"):
                return self.status()
            self._url, self._error = None, None
            exe = exe_path()
            if not exe.is_file():
                self._state = "error"
                self._error = (f"cloudflared.exe is not installed. Put it at {DEFAULT_EXE} "
                               "(download cloudflared-windows-amd64.exe from Cloudflare and rename it).")
                return self.status()
            argv = [str(exe), "tunnel", "--no-autoupdate", "--url", f"http://127.0.0.1:{port}"]
            if exe.suffix.lower() == ".py":
                argv = [sys.executable] + argv
            flags = 0x08000000 | 0x00000200 if os.name == "nt" else 0  # NO_WINDOW | NEW_PROCESS_GROUP
            try:
                p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.PIPE, creationflags=flags, close_fds=True)
            except OSError as e:
                self._state = "error"
                self._error = f"The tunnel program could not be started: {e.strerror or e}"
                return self.status()
            self._gen += 1
            self._image = Path(argv[0]).name
            self._proc, self._port = p, port
            self._state = "starting"
            self._started_at, self._started_mono = time.time(), self._clock()
            self._write_pid(p.pid)
            threading.Thread(target=self._read_stderr, args=(p, self._gen), daemon=True,
                             name="tunnel-stderr").start()
            log.info("tunnel starting (pid %s)", p.pid)  # never log the address
            return self.status()

    def _read_stderr(self, p: subprocess.Popen, gen: int) -> None:
        try:
            for raw in iter(p.stderr.readline, b""):  # keep draining so cloudflared never blocks on a full pipe
                url = parse_url(raw.decode("utf-8", "replace"))
                if url:
                    with self._lock:
                        if gen == self._gen and self._proc is p and self._state == "starting":
                            self._url, self._state = url, "running"
                            self._write_pid(p.pid)
                            log.info("tunnel is running")
        except (OSError, ValueError):
            pass

    def _terminate_owned(self) -> None:
        p, pid = self._proc, self._adopted_pid
        if p is not None:
            try:
                p.terminate()  # by handle = by PID
                try:
                    p.wait(STOP_WAIT_S)
                except subprocess.TimeoutExpired:
                    _kill_pid(p.pid)
                    p.wait(STOP_WAIT_S)
            except (OSError, subprocess.TimeoutExpired):
                pass
            try:
                p.stderr.close()
            except OSError:
                pass
        elif pid is not None:
            _kill_pid(pid)
        self._proc, self._adopted_pid, self._url = None, None, None
        self._clear_pid()

    def stop(self) -> dict:
        with self._lock:
            self._adopt()
            self._gen += 1
            self._terminate_owned()
            self._state, self._error, self._started_at = "stopped", None, None
            log.info("tunnel stopped")
            return self.status()


manager = TunnelManager()
