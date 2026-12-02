"""v0.9.5 'Anywhere' server tests: tailscale.py detection with a fake runner (running, needs_login, stopped,
not installed, junk output, timeout, ipconfig fallback, cache), /admin/status fields, public /api/addresses,
/qr.png?via=, landing page, CLI status output, MCP server_status. Temp data only; port label 8022 (no socket
opened); no wall-clock dependence (cache tested with a patched monotonic clock).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v095.py"""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv095_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8022"
os.environ["GYMBUDDY_HOST_IP"] = "192.168.1.50"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import mcp_tools as T  # noqa: E402
import tailscale as ts  # noqa: E402

assert str(T.DATA) == str(TMP)
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


EXE = lambda: "C:\\fake\\tailscale.exe"
NOEXE = lambda: None


def status_json(state, ips=("100.101.102.103", "fd7a::1"), dns="laptop.tail1234.ts.net."):
    return json.dumps({"BackendState": state, "Self": {"TailscaleIPs": list(ips), "DNSName": dns}})


def fake(out="", rc=0, ipconfig="", exc=None):
    def run(args, timeout):
        if exc and "status" in args:
            raise exc
        if "ipconfig" in args:
            return 0, ipconfig
        return rc, out
    return run


def d(runner, finder=EXE):
    return ts.detect(runner=runner, finder=finder)


r = d(fake(status_json("Running")))
check("running", r["state"] == "running" and r["installed"] and r["ip"] == "100.101.102.103")
check("dns trailing dot stripped", r["dns_name"] == "laptop.tail1234.ts.net")
r = d(fake(status_json("Running", ips=["fd7a::1", "192.168.0.4", "100.64.0.1"])))
check("first CGNAT ipv4 picked", r["ip"] == "100.64.0.1")
r = d(fake(status_json("Running", ips=["100.128.0.1"])))
check("ip outside range not running", r["state"] != "running" and r["ip"] is None)
r = d(fake(status_json("NeedsLogin", ips=[], dns="")))
check("needs_login", r["state"] == "needs_login" and r["installed"] and r["ip"] is None)
r = d(fake(status_json("Stopped", ips=[], dns="")))
check("stopped", r["state"] == "stopped" and r["installed"])
r = d(fake(), finder=NOEXE)
check("not installed", r == {"installed": False, "state": "not_installed", "ip": None, "dns_name": None})
r = d(fake("not json at all {{"))
check("junk output -> unknown", r["state"] == "unknown" and r["installed"])
r = d(fake("[1,2,3]"))
check("json non-object -> unknown", r["state"] == "unknown")
r = d(fake(json.dumps({"BackendState": 5})))
check("bad BackendState type -> unknown", r["state"] == "unknown")
r = d(fake(status_json("Starting")))
check("other state -> unknown", r["state"] == "unknown")
r = d(fake(exc=subprocess.TimeoutExpired("tailscale", 3)))
check("timeout -> unknown, no raise", r["state"] == "unknown" and r["installed"])
r = d(fake(exc=OSError("boom")))
check("OSError -> unknown", r["state"] == "unknown")
r = d(fake(exc=RuntimeError("x")))
check("any exception swallowed", r["state"] == "unknown")


def boom_finder():
    raise RuntimeError("finder")


r = d(fake(), finder=boom_finder)
check("finder exception swallowed", r["state"] in ts.STATES)
IPC = ("Ethernet adapter Tailscale:\n\n   IPv4 Address. . . . . : 100.90.80.70\n\n"
       "Ethernet adapter Eth:\n   IPv4 Address. . . . . : 192.168.1.5\n")
r = d(fake("junk", ipconfig=IPC))
check("ipconfig fallback when status junk", r["state"] == "running" and r["ip"] == "100.90.80.70")
r = d(fake(exc=subprocess.TimeoutExpired("t", 3), ipconfig=IPC))
check("ipconfig fallback on timeout", r["state"] == "running")
r = d(fake(ipconfig=IPC), finder=NOEXE)
check("no exe but Tailscale adapter present", r["state"] == "running")
OTHER = "Ethernet adapter Other VPN:\n   IPv4 Address. . . . . : 100.90.80.70\n"
r = d(fake(ipconfig=OTHER), finder=NOEXE)
check("no exe and unnamed CGNAT adapter -> not_installed", r["state"] == "not_installed")
check("is_tailscale_ip", ts.is_tailscale_ip("100.127.255.254") and not ts.is_tailscale_ip("100.128.0.0")
      and not ts.is_tailscale_ip("junk") and not ts.is_tailscale_ip("fd7a::1"))

# real detection on this machine must be clean (Tailscale is not installed here)
ts.set_runner(None)
ts.set_finder(None)
real = ts.detect(use_cache=False)
check("real detect never raises, valid state", real["state"] in ts.STATES)
ts.set_finder(NOEXE)
# tolerant: with Tailscale installed the adapter fallback may report another state; never raises either way
check("real runner, no exe -> valid state (not_installed when Tailscale is absent)", ts.detect(use_cache=False)["state"] in ts.STATES)

# default runner: hidden window flag + timeout wiring
calls = {}
orig = subprocess.run


def fake_run(args, **kw):
    calls.update(kw)

    class P:
        returncode = 0
        stdout = b"{}"
    return P()


subprocess.run = fake_run
try:
    ts.default_runner(["x"], 3)
finally:
    subprocess.run = orig
check("timeout passed", calls.get("timeout") == 3)
if sys.platform.startswith("win"):
    check("CREATE_NO_WINDOW", calls.get("creationflags") == 0x08000000)

# cache: patched clock
n = {"calls": 0}


def counting(args, timeout):
    n["calls"] += 1
    return 0, status_json("Running")


clock = {"t": 1000.0}
real_mono = ts.time.monotonic
ts.time.monotonic = lambda: clock["t"]
try:
    ts.set_runner(counting)
    ts.set_finder(EXE)
    ts.detect()
    ts.detect()
    check("cached within 10 s", n["calls"] == 1)
    clock["t"] += 11
    ts.detect()
    check("refresh after 10 s", n["calls"] == 2)
finally:
    ts.time.monotonic = real_mono

# ------------------------------------------------------------- HTTP surface
c = TestClient(main.app, client=("127.0.0.1", 5001))
A = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}


def setts(out, finder=EXE, **kw):
    ts.set_finder(finder)
    ts.set_runner(fake(out, **kw))


setts(status_json("Running"))
s = c.get("/admin/status", headers=A).json()
t = s["tailscale"]
check("status tailscale block", {k: v for k, v in t.items() if k != "funnel"} == {"installed": True, "state": "running", "ip": "100.101.102.103",
                                      "dns_name": "laptop.tail1234.ts.net",
                                      "url": "http://100.101.102.103:8022",
                                      "name_url": "http://laptop.tail1234.ts.net:8022"})
check("status addresses both", s["addresses"] == [{"kind": "lan", "url": "http://192.168.1.50:8022"},
                                                  {"kind": "tailscale", "url": "http://100.101.102.103:8022"}])
check("lan_url kept", s["lan_url"] == "http://192.168.1.50:8022")
r = c.get("/api/addresses")
check("public /api/addresses no token", r.status_code == 200 and r.json() == {"addresses": s["addresses"]})
remote = TestClient(main.app, client=("100.101.1.1", 5))
check("/api/addresses from tailnet address", remote.get("/api/addresses").status_code == 200)
check("admin stays loopback-only", remote.get("/admin/status", headers=A).status_code in (401, 403))
qr_lan = c.get("/qr.png").content
qr_ts = c.get("/qr.png?via=tailscale")
check("qr png default", qr_lan[:8] == b"\x89PNG\r\n\x1a\n")
check("qr tailscale is png and differs", qr_ts.content[:4] == b"\x89PNG" and qr_ts.content != qr_lan)
check("qr via=lan equals default", c.get("/qr.png?via=lan").content == qr_lan)
check("qr bad via -> lan", c.get("/qr.png?via=zzz").content == qr_lan)
page = c.get("/").text
check("landing both blocks", "At home (Wi-Fi)" in page and "Anywhere (Tailscale app needed)" in page
      and "http://100.101.102.103:8022" in page and "http://192.168.1.50:8022" in page
      and "/qr.png?via=tailscale" in page and "/qr.png?via=lan" in page)

for name, out, kw, st in (("needs_login", status_json("NeedsLogin", ips=[], dns=""), {}, "needs_login"),
                          ("stopped", status_json("Stopped", ips=[], dns=""), {}, "stopped"),
                          ("junk", "%%%", {}, "unknown"),
                          ("timeout", "", {"exc": subprocess.TimeoutExpired("t", 3)}, "unknown")):
    setts(out, **kw)
    s = c.get("/admin/status", headers=A).json()
    check(f"{name}: status", s["tailscale"]["state"] == st and s["tailscale"]["url"] is None
          and s["tailscale"]["name_url"] is None)
    check(f"{name}: lan only", [a["kind"] for a in s["addresses"]] == ["lan"])
    check(f"{name}: api/addresses lan only",
          [a["kind"] for a in c.get("/api/addresses").json()["addresses"]] == ["lan"])
    check(f"{name}: qr falls back to lan", c.get("/qr.png?via=tailscale").content == qr_lan)
    p = c.get("/").text
    check(f"{name}: landing hides second block", "Anywhere (Tailscale app needed)" not in p
          and "via=tailscale" not in p and "Tailscale running" in p)

setts("", finder=NOEXE)
s = c.get("/admin/status", headers=A).json()
check("not_installed status", s["tailscale"]["state"] == "not_installed"
      and s["tailscale"]["installed"] is False and s["tailscale"]["ip"] is None)

# ------------------------------------------------------------- CLI + MCP
import gymbuddy_cli as cli  # noqa: E402

setts(status_json("Running"))
st = c.get("/admin/status", headers=A).json()
cli.is_running = lambda: True
cli._status = lambda: st
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    cli.cmd_status([])
o = buf.getvalue()
check("cli status both addresses",
      "http://192.168.1.50:8022" in o and "http://100.101.102.103:8022" in o and "Anywhere" in o)
setts("junk")
st2 = c.get("/admin/status", headers=A).json()
cli._status = lambda: st2
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    cli.cmd_status([])
check("cli status without tailscale", "not available" in buf.getvalue() and "100." not in buf.getvalue())
seen = {}
cli._req = lambda method, path, **kw: (seen.__setitem__("path", path), b"\x89PNG")[1]
cli.os.startfile = lambda p: None
cli.cmd_qr(["--via", "tailscale"])
check("cli qr --via tailscale", seen["path"] == "/qr.png?via=tailscale")
cli.cmd_qr([])
check("cli qr default lan", seen["path"] == "/qr.png?via=lan")
try:
    cli.cmd_qr(["--via", "bogus"])
    check("cli qr bad via", False)
except cli.CliError:
    check("cli qr bad via", True)

ss = T.server_status()
check("MCP server_status has addresses key (empty when http down)", ss["addresses"] == [])


class _R:
    def __init__(self, body):
        self.body, self.status = body, 200

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def read(self):
        return self.body


def fake_open(url, timeout=0):
    if url.endswith("/api/health"):
        return _R(b"{}")
    return _R(json.dumps({"addresses": [{"kind": "lan", "url": "http://x:8022"}]}).encode())


_o = urllib.request.urlopen
urllib.request.urlopen = fake_open
try:
    ss = T.server_status()
finally:
    urllib.request.urlopen = _o
check("MCP server_status addresses", ss["http_server_running"] and ss["addresses"][0]["kind"] == "lan")

print(("\nFAILED: %d" % len(fails)) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
