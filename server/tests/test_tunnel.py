"""Cloudflare tunnel manager, admin endpoints, addresses, landing QR, CLI. Uses a FAKE cloudflared (a Python
script that prints a fake trycloudflare address): the real cloudflared.exe is never run, no real tunnel opens.
Temp data only; spare port 8024 (in-process tests never listen; the CLI part starts its own uvicorn on 8024).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_tunnel.py"""
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbtun_"))
FAKE = Path(__file__).resolve().parent / "fixtures" / "fake_cloudflared.py"
ARGS_OUT = TMP / "args.txt"
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8024"
os.environ["GYMBUDDY_CLOUDFLARED"] = str(FAKE)
os.environ["FAKE_CF_ARGS_OUT"] = str(ARGS_OUT)
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import tunnel  # noqa: E402
import admin  # noqa: E402

TOK = (TMP / "admin_token").read_text().strip()
H = {"X-Admin-Token": TOK}
local = TestClient(main.app, client=("127.0.0.1", 5000))
lan = TestClient(main.app, client=("192.168.1.5", 123))
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


def wait_for(pred, timeout=15.0):
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return True
        time.sleep(0.05)
    return False


def get():
    return local.get("/admin/tunnel", headers=H).json()


def alive(pid):
    return tunnel._pid_alive(pid)


pf = TMP / "tunnel.pid"

# --- url parsing
check("parse: plain line", tunnel.parse_url("INF |  https://Some-Words-1.trycloudflare.com  |") == "https://some-words-1.trycloudflare.com")
check("parse: api host ignored", tunnel.parse_url("Failed https://api.trycloudflare.com/tunnel") is None)
check("parse: other domain ignored", tunnel.parse_url("https://evil.example.com/x.trycloudflare.com") is None)
check("parse: http not accepted", tunnel.parse_url("http://abc.trycloudflare.com") is None)
check("parse: empty", tunnel.parse_url("") is None and tunnel.parse_url(None) is None)

# --- guard: every tunnel route is admin-only
for method, p in (("get", "/admin/tunnel"), ("post", "/admin/tunnel/start"), ("post", "/admin/tunnel/stop")):
    check(f"lan + token {p} 403", getattr(lan, method)(p, headers=H).status_code == 403)
    check(f"loopback no token {p} 403", getattr(local, method)(p).status_code == 403)
    check(f"loopback bad token {p} 403", getattr(local, method)(p, headers={"X-Admin-Token": "x" * 43}).status_code == 403)
check("nothing started by refused calls", get()["state"] == "stopped")

# --- not installed
os.environ["GYMBUDDY_CLOUDFLARED"] = str(TMP / "missing" / "cloudflared.exe")
g = get()
check("not installed reported", g["installed"] is False and g["state"] == "stopped" and g["url"] is None)
r = local.post("/admin/tunnel/start", headers=H).json()
check("start when not installed -> error with the path", r["state"] == "error" and r["installed"] is False
      and "tools" in r["error"] and "cloudflared.exe" in r["error"])
check("error is sticky until stop", get()["state"] == "error")
check("stop clears the error", local.post("/admin/tunnel/stop", headers=H).json()["state"] == "stopped")
check("no pid file left", not pf.exists())

# --- happy path
os.environ["GYMBUDDY_CLOUDFLARED"] = str(FAKE)
os.environ["FAKE_CF_MODE"] = "ok"
r = local.post("/admin/tunnel/start", headers=H).json()
check("start returns right away (starting or running)", r["state"] in ("starting", "running") and r["installed"] is True)
check("becomes running with url", wait_for(lambda: get()["state"] == "running"))
g = get()
check("url parsed (api host skipped)", g["url"] == "https://fake-words-here.trycloudflare.com")
check("started_at set, no error", bool(g["started_at"]) and g["error"] is None)
check("exact cloudflared arguments", wait_for(ARGS_OUT.exists) and
      ARGS_OUT.read_text() == "tunnel --no-autoupdate --url http://127.0.0.1:8024")
pid = json.loads(pf.read_text())["pid"]
check("pid file under data dir, child alive", alive(pid))
check("second start is a no-op (same pid)", local.post("/admin/tunnel/start", headers=H).json()["state"] == "running"
      and json.loads(pf.read_text())["pid"] == pid)

# --- addresses + qr + landing while running
st = local.get("/admin/status", headers=H).json()
check("status addresses include tunnel", {"kind": "tunnel", "url": "https://fake-words-here.trycloudflare.com"} in st["addresses"])
check("/api/addresses (local) includes tunnel", any(a["kind"] == "tunnel" for a in local.get("/api/addresses").json()["addresses"]))
px = {"X-Forwarded-For": "1.2.3.4", "Cf-Connecting-Ip": "1.2.3.4"}
check("/api/addresses through the tunnel hides it", all(a["kind"] not in ("tunnel", "lan") for a in
                                                         local.get("/api/addresses", headers=px).json()["addresses"]))
land = local.get("/").text
check("landing has tunnel QR block", "Anywhere (tunnel)" in land and "/qr.png?via=tunnel" in land
      and "fake-words-here.trycloudflare.com" in land)
land_px = local.get("/", headers=px).text
check("landing through the tunnel has no tunnel block / LAN", "Anywhere (tunnel)" not in land_px and "via=lan" not in land_px)
q = local.get("/qr.png?via=tunnel")
check("qr via=tunnel is a png", q.status_code == 200 and q.headers["content-type"] == "image/png" and q.content[:4] == b"\x89PNG")
check("qr via=tunnel through the tunnel is refused", local.get("/qr.png?via=tunnel", headers=px).status_code == 404)
check("registration default is invite once a tunnel exists", main.registration_state()["mode"] == "invite")

# --- admin pages stay blocked through proxy headers (even from loopback with the right token)
for hdr in ({"X-Forwarded-For": "1.2.3.4"}, {"Cf-Connecting-Ip": "1.2.3.4"}, {"Via": "1.1 cloudflare"},
            {"X-Forwarded-Proto": "https"}, {"X-Real-Ip": "1.2.3.4"}):
    h = dict(H, **hdr)
    check(f"admin blocked via {list(hdr)[0]}", all(
        local.get(p, headers=h).status_code == 403 for p in ("/admin/status", "/admin/tunnel"))
        and local.post("/admin/tunnel/stop", headers=h).status_code == 403
        and local.post("/admin/tunnel/start", headers=h).status_code == 403)
check("blocked calls did not stop the tunnel", get()["state"] == "running")

# --- redaction
check("redact hides the address", "fake-words" not in admin.redact("GET https://fake-words-here.trycloudflare.com/x"))
check("log ring never saw the address", not any("fake-words" in ln for ln in admin.ring.lines))

# --- stop by PID
r = local.post("/admin/tunnel/stop", headers=H).json()
check("stop -> stopped, url gone", r["state"] == "stopped" and r["url"] is None)
check("child process is gone", wait_for(lambda: not alive(pid)))
check("pid file removed", not pf.exists())
check("addresses lose the tunnel", all(a["kind"] != "tunnel" for a in local.get("/admin/status", headers=H).json()["addresses"]))
check("landing loses the block", "Anywhere (tunnel)" not in local.get("/").text)
check("qr via=tunnel 404 when stopped", local.get("/qr.png?via=tunnel").status_code == 404)
check("stop twice is fine", local.post("/admin/tunnel/stop", headers=H).json()["state"] == "stopped")

# --- child exits by itself
os.environ["FAKE_CF_MODE"] = "exit"
local.post("/admin/tunnel/start", headers=H)
check("child that exits -> error with exit code", wait_for(lambda: get()["state"] == "error")
      and "exit code 3" in get()["error"])
check("stop after an error returns to stopped", local.post("/admin/tunnel/stop", headers=H).json()["state"] == "stopped")

# --- no URL within the timeout
os.environ["FAKE_CF_MODE"] = "nourl"
tunnel.START_TIMEOUT_S = 1.0
local.post("/admin/tunnel/start", headers=H)
pid2 = json.loads(pf.read_text())["pid"]
check("starting while waiting", get()["state"] == "starting")
check("timeout -> error 'did not give an address'", wait_for(lambda: get()["state"] == "error")
      and "did not give an address" in get()["error"])
check("timed-out child was stopped", wait_for(lambda: not alive(pid2)))
local.post("/admin/tunnel/stop", headers=H)

# --- api-only noise never counts as an address
os.environ["FAKE_CF_MODE"] = "apionly"
local.post("/admin/tunnel/start", headers=H)
time.sleep(0.6)
check("api.trycloudflare.com line is not an address", get()["state"] == "starting" and get()["url"] is None)
local.post("/admin/tunnel/stop", headers=H)
tunnel.START_TIMEOUT_S = 30.0

# --- failed to start
os.environ["GYMBUDDY_CLOUDFLARED"] = str(TMP)  # a folder: is_file() false -> not installed
check("folder as exe -> not installed", local.post("/admin/tunnel/start", headers=H).json()["installed"] is False)
local.post("/admin/tunnel/stop", headers=H)
bad = TMP / "broken.exe"
bad.write_bytes(b"not a program")
os.environ["GYMBUDDY_CLOUDFLARED"] = str(bad)
r = local.post("/admin/tunnel/start", headers=H).json()
check("unrunnable exe -> error 'could not be started'", r["state"] == "error" and "could not be started" in r["error"])
local.post("/admin/tunnel/stop", headers=H)
os.environ["GYMBUDDY_CLOUDFLARED"] = str(FAKE)

# --- adoption after a server restart (same pid, still alive), then stop by pid
os.environ["FAKE_CF_MODE"] = "ok"
local.post("/admin/tunnel/start", headers=H)
check("running again", wait_for(lambda: get()["state"] == "running"))
pid3 = json.loads(pf.read_text())["pid"]
fresh = tunnel.TunnelManager()
main._TUN = fresh  # the old manager's handle is dropped, as after a restart (the child keeps running)
check("a fresh manager adopts the live tunnel", get()["state"] == "running" and get()["url"].endswith(".trycloudflare.com"))
local.post("/admin/tunnel/stop", headers=H)
check("adopted tunnel is stopped by its pid", wait_for(lambda: not alive(pid3)) and get()["state"] == "stopped")
pf.write_text(json.dumps({"pid": 99999999, "url": "https://x.trycloudflare.com", "image": "python.exe"}))
check("stale pid file is ignored and removed", get()["state"] == "stopped" and not pf.exists())
pf.write_text(json.dumps({"pid": os.getpid(), "url": "https://x.trycloudflare.com", "image": "cloudflared.exe"}))
check("live pid of a different program (reused pid) is not adopted", get()["state"] == "stopped" and not pf.exists())

# --- no code path kills by image name
src = (SERVER / "tunnel.py").read_text(encoding="utf-8") + (SERVER / "gymbuddy_cli.py").read_text(encoding="utf-8")
check("no /IM or -Name kill anywhere", "/IM" not in src and "Stop-Process" not in src and "pkill" not in src
      and "killall" not in src)

# --- CLI against a real uvicorn on 8024 (temp data, fake cloudflared)
CLI = SERVER / "gymbuddy_cli.py"
venv = SERVER / ".venv" / "Scripts" / "python.exe"
PY = str(venv if venv.is_file() else sys.executable)
CTMP = Path(tempfile.mkdtemp(prefix="gbtuncli_"))
env = dict(os.environ, GYMBUDDY_DATA=str(CTMP), GYMBUDDY_DB=str(CTMP / "c.db"), GYMBUDDY_PORT="8024",
           GYMBUDDY_CLOUDFLARED=str(FAKE), FAKE_CF_MODE="ok", GYMBUDDY_TUNNEL_WAIT="20")
env.pop("FAKE_CF_ARGS_OUT", None)


def launch():
    return subprocess.Popen([PY, "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8024"],
                            cwd=str(SERVER), env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def cli(*a):
    r = subprocess.run([PY, str(CLI), *a], env=env, capture_output=True, text=True, timeout=90)
    return r.returncode, (r.stdout + r.stderr)


def up():
    try:
        return urllib.request.urlopen("http://127.0.0.1:8024/api/health", timeout=1).status == 200
    except Exception:
        return False


srv = launch()
try:
    check("cli: test server up on 8024", wait_for(up, 40))
    rc, out = cli("tunnel", "status")
    check("cli status stopped", rc == 0 and "Tunnel: STOPPED" in out)
    rc, out = cli("tunnel", "start")
    check("cli start prints the address", rc == 0 and "https://fake-words-here.trycloudflare.com" in out
          and "changes every time" in out)
    rc, out = cli("tunnel", "status")
    check("cli status running with address", rc == 0 and "RUNNING" in out and "fake-words-here" in out)
    rc, out = cli("status")
    check("cli main status lists the tunnel", "Tunnel" in out and "fake-words-here" in out)
    rc, out = cli("tunnel", "stop")
    check("cli stop", rc == 0 and "STOPPED" in out)
    rc, out = cli("tunnel", "bogus")
    check("cli bad usage", rc == 1 and "usage" in out)
    env["GYMBUDDY_CLOUDFLARED"] = str(CTMP / "nope.exe")
    srv.terminate()
    srv.wait(10)
    srv = launch()
    check("cli: server back up", wait_for(up, 40))
    rc, out = cli("tunnel", "start")
    check("cli start when not installed -> exit 1 + explanation", rc == 1 and "not installed" in out)
finally:
    srv.terminate()  # the child we started, by handle
    try:
        srv.wait(10)
    except subprocess.TimeoutExpired:
        srv.kill()

print()
print("FAILED: " + ", ".join(fails) if fails else "ALL PASSED")
sys.exit(1 if fails else 0)
