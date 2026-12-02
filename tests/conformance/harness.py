"""Conformance harness: start (or attach to) a GymBuddy server for the black-box suite.

Only plain HTTP is used to talk to the server. The harness also needs the server's DATA DIRECTORY (to read the
admin token file and to check the files the spec says the server writes), so it always owns that directory.

Three ways to get a server (first match wins):

  1. GYMBUDDY_BASE_URL + GYMBUDDY_TEST_DATA  attach to a server somebody else started with GYMBUDDY_DATA set to
     GYMBUDDY_TEST_DATA (a THROWAWAY folder prepared with `harness.py prepare <dir>`). The suite never stops it.
  2. GYMBUDDY_SERVER_CMD  a command line for ANY implementation (e.g. the Rust binary). Placeholders: {port},
     {data}. The harness prepares a throwaway data dir, sets GYMBUDDY_DATA / GYMBUDDY_DB / GYMBUDDY_PORT /
     GYMBUDDY_BACKUP_DELAY / GYMBUDDY_HOST_IP / GYMBUDDY_CLOUDFLARED, starts it, waits for /api/health, and stops
     it at the end (POST /admin/shutdown, then the process handle).
  3. default: a TEMPORARY COPY of the Python reference server (server\\*.py + data_assets copied to a temp
     folder) run with server\\.venv python and `-m uvicorn main:app --host 127.0.0.1 --port <port>`.

Safety rules (owner's): never port 8000, never the real server\\data. The port (env GYMBUDDY_TEST_PORT, default
18000) must be free; if anything already listens there the run stops instead of attaching to it.
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import httpx

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
SERVER_SRC = REPO / "server"
DEFAULT_PORT = 18000
FORBIDDEN_PORTS = {8000}
HOST_IP = "192.0.2.10"          # TEST-NET-1 documentation address: the server's "LAN address" in tests

# version.json the suite installs (min_build 40, history maps 1.1.0 -> 45 so the User-Agent rule can be tested)
VERSION_JSON = {
    "version": "1.2.3", "build": 50, "apk_url": "/download/gymbuddy.apk", "notes": "conformance <b>notes</b>",
    "major": ["Big thing"], "minor": ["Small thing"], "min_build": 40,
    "history": [{"version": "1.2.3", "build": 50, "major": ["Big thing"], "minor": ["Small thing"]},
                {"version": "1.1.0", "build": 45, "major": [], "minor": ["Older"]},
                {"version": "0.9.0", "build": 30, "major": [], "minor": ["Ancient"]}],
}
FAKE_APK = b"PK\x03\x04conformance-fake-apk" + bytes(range(256)) * 4


def prepare_data_dir(data: Path) -> None:
    """Throwaway data dir the suite expects: version.json, a fake APK, label settings that never run a real engine."""
    data = Path(data)
    real = (SERVER_SRC / "data").resolve()
    if data.resolve() == real or real in data.resolve().parents:
        raise SystemExit("refusing to use the owner's real server\\data folder")
    (data / "apk").mkdir(parents=True, exist_ok=True)
    (data / "apk" / "gymbuddy.apk").write_bytes(FAKE_APK)
    (data / "version.json").write_text(json.dumps(VERSION_JSON), encoding="utf-8")
    # label jobs: the engine path does not exist, RAM gate 0 and no start delay -> a queued job fails fast and
    # harmlessly ("engine not found"); nothing heavy ever runs on the test machine.
    settings = {"labels": {"python": str(data / "no-label-engine" / "python.exe"), "min_free_mb_read": 0,
                           "min_free_mb_cutout": 0, "start_delay_s": 0, "auto_queue": False,
                           "busy_wait_s": 2, "backoff_first_s": 1}}
    (data / "settings.json").write_text(json.dumps(settings, indent=2), encoding="utf-8")


def port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.5)
        return s.connect_ex(("127.0.0.1", port)) != 0


def wait_health(base: str, proc=None, timeout: float = 40.0) -> None:
    end = time.time() + timeout
    while time.time() < end:
        if proc is not None and proc.poll() is not None:
            raise RuntimeError(f"server exited early with code {proc.returncode}")
        try:
            r = httpx.get(base + "/api/health", timeout=2)
            if r.status_code == 200 and r.json().get("server") == "gymbuddy":
                return
        except Exception:
            pass
        time.sleep(0.3)
    raise RuntimeError("server did not become healthy in time")


class Server:
    """A running server under test: base_url, data_dir, port, and how to stop it."""

    def __init__(self):
        self.proc = None
        self.tmp = None
        self.owned = False
        self.base_url = ""
        self.data_dir = None
        self.port = 0
        self.kind = ""
        self.log_path = None

    # ------------------------------------------------------------------ start
    def start(self) -> "Server":
        base = os.environ.get("GYMBUDDY_BASE_URL", "").rstrip("/")
        if base:
            d = os.environ.get("GYMBUDDY_TEST_DATA")
            if not d:
                raise SystemExit("GYMBUDDY_BASE_URL needs GYMBUDDY_TEST_DATA (the server's throwaway data dir)")
            self.base_url, self.data_dir, self.kind = base, Path(d), "attached"
            self.port = httpx.URL(base).port or 80
            if self.port in FORBIDDEN_PORTS:
                raise SystemExit("refusing to test against port 8000 (the owner's live server)")
            wait_health(base, timeout=10)
            return self
        self.port = int(os.environ.get("GYMBUDDY_TEST_PORT") or DEFAULT_PORT)
        if self.port in FORBIDDEN_PORTS:
            raise SystemExit("refusing port 8000 (the owner's live server)")
        if not port_free(self.port):
            raise SystemExit(f"port {self.port} is busy; set GYMBUDDY_TEST_PORT to a free port")
        self.tmp = Path(tempfile.mkdtemp(prefix="gb_conformance_"))
        self.data_dir = self.tmp / "data"
        prepare_data_dir(self.data_dir)
        fake_cf = os.environ.get("GYMBUDDY_TEST_FAKE_CLOUDFLARED")
        if not fake_cf:
            fake_cf = self.tmp / "fake_cloudflared.py"
            shutil.copy2(HERE / "fixtures" / "fake_cloudflared.py", fake_cf)
        env = dict(os.environ)
        for k in list(env):
            if k.upper().startswith("PYTHON"):
                env.pop(k)
        env.update(GYMBUDDY_DATA=str(self.data_dir), GYMBUDDY_DB=str(self.data_dir / "gymbuddy.db"),
                   GYMBUDDY_PORT=str(self.port), GYMBUDDY_BACKUP_DELAY="2", GYMBUDDY_HOST_IP=HOST_IP,
                   GYMBUDDY_CLOUDFLARED=str(fake_cf), FAKE_CF_MODE="ok")
        cmd_tpl = os.environ.get("GYMBUDDY_SERVER_CMD")
        self.log_path = self.tmp / "server.log"
        log = open(self.log_path, "wb")
        if cmd_tpl:
            cmd = cmd_tpl.format(port=self.port, data=str(self.data_dir))
            self.kind = "custom"
            self.proc = subprocess.Popen(cmd, shell=True, env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                         cwd=str(self.tmp))
        else:
            src = self.tmp / "server"
            src.mkdir()
            for p in SERVER_SRC.glob("*.py"):
                shutil.copy2(p, src / p.name)
            shutil.copytree(SERVER_SRC / "data_assets", src / "data_assets")
            py = SERVER_SRC / ".venv" / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
            py = py if py.is_file() else Path(sys.executable)
            self.kind = "python-reference (temp copy)"
            self.proc = subprocess.Popen([str(py), "-m", "uvicorn", "main:app", "--host", "127.0.0.1",
                                          "--port", str(self.port)], cwd=str(src), env=env,
                                         stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        self.owned = True
        self.base_url = f"http://127.0.0.1:{self.port}"
        try:
            wait_health(self.base_url, self.proc)
        except Exception:
            self.stop()
            raise
        return self

    # ------------------------------------------------------------------- stop
    def admin_token(self) -> str:
        return (self.data_dir / "admin_token").read_text(encoding="utf-8").strip()

    def stop(self) -> None:
        if not self.owned:
            return
        if self.proc is not None and self.proc.poll() is None:
            try:
                httpx.post(self.base_url + "/admin/shutdown", headers={"X-Admin-Token": self.admin_token()}, timeout=3)
            except Exception:
                pass
            try:
                self.proc.wait(12)
            except subprocess.TimeoutExpired:
                self.proc.kill()        # our own child, by handle (never by image name)
                try:
                    self.proc.wait(10)
                except subprocess.TimeoutExpired:
                    pass
        self.owned = False
        if self.tmp is not None and not os.environ.get("GYMBUDDY_KEEP_TEMP"):
            shutil.rmtree(self.tmp, ignore_errors=True)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "prepare":
        prepare_data_dir(Path(sys.argv[2]))
        print("prepared", sys.argv[2])
    else:
        print("usage: harness.py prepare <throwaway data dir>")
