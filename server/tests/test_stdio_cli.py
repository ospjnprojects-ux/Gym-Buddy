"""End-to-end: MCP over real stdio + CLI start/status/users/backup/stop on port 8013, temp data dir.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_stdio_cli.py"""
import asyncio
import json
import os
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbe2e_"))
ENV = dict(os.environ, GYMBUDDY_DATA=str(TMP), GYMBUDDY_DB=str(TMP / "e.db"), GYMBUDDY_PORT="8013")
SERVER = Path(__file__).resolve().parent.parent
PY = sys.executable
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


def cli(*a, inp=None):
    p = subprocess.run([PY, str(SERVER / "gymbuddy_cli.py"), *a], env=ENV, capture_output=True, text=True, timeout=90, input=inp)
    return p.returncode, (p.stdout + p.stderr).strip()


def http(method, path, body=None, headers=None):
    req = urllib.request.Request("http://127.0.0.1:8013" + path, method=method, headers={"Content-Type": "application/json", **(headers or {})},
                                 data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(req, timeout=5) as r:
        return json.loads(r.read())


# ---- CLI
rc, out = cli("status")
check("status when stopped -> exit 1", rc == 1 and "STOPPED" in out)
rc, out = cli("start")
print("   ", out)
check("start ok", rc == 0 and "started" in out)
pid = int((TMP / "server.pid").read_text())
rc, out = cli("start")
check("start again is no-op", rc == 0 and "already running" in out)
rc, out = cli("status")
print(out)
check("status running exit 0", rc == 0 and "RUNNING" in out)
check("admin from this machine ok, health public", http("GET", "/api/health")["ok"])
try:
    urllib.request.urlopen("http://127.0.0.1:8013/admin/status", timeout=3)
    check("admin without token rejected", False)
except urllib.error.HTTPError as e:
    check("admin without token rejected", e.code == 403)

r = http("POST", "/api/auth/register", {"username": "bob", "password": "bobpass1"})
rc, out = cli("users", "list")
check("users list", rc == 0 and "bob" in out)
rc, out = cli("users", "disable", "bob")
check("users disable", rc == 0)
try:
    http("POST", "/api/auth/login", {"username": "bob", "password": "bobpass1"})
    check("disabled login 403", False)
except urllib.error.HTTPError as e:
    check("disabled login 403", e.code == 403)
rc, out = cli("users", "enable", "bob")
check("users enable", rc == 0 and http("POST", "/api/auth/login", {"username": "bob", "password": "bobpass1"})["token"])
rc, out = cli("users", "disable", "nobody")
check("unknown user exit 1", rc == 1 and "no such user" in out)
rc, out = cli("backup")
print("   ", out)
check("backup", rc == 0 and len(list((TMP / "backups").glob("*.db"))) == 1)
rc, out = cli("mcp", "off")
rc2, out2 = cli("mcp", "status")
check("mcp off/status", rc == 0 and "OFF" in out2)
cli("mcp", "on")
rc, out = cli("mcp", "config")
check("mcp config snippets", rc == 0 and "mcpServers" in out and "claude mcp add" in out)
print(out)
# ---- MCP over stdio against the same temp DB while HTTP server is running
from mcp import ClientSession, StdioServerParameters  # noqa: E402
from mcp.client.stdio import stdio_client  # noqa: E402


async def stdio():
    params = StdioServerParameters(command=PY, args=[str(SERVER / "gymbuddy_mcp.py")], env=ENV)
    async with stdio_client(params) as (r, w):
        async with ClientSession(r, w) as s:
            init = await s.initialize()
            tools = await s.list_tools()
            res = await s.call_tool("list_users", {})
            blocked = await s.call_tool("add_note", {"username": "bob", "title": "x", "body": "y"})
            cli("mcp", "off")
            off = await s.call_tool("list_users", {})
            cli("mcp", "on")
            http_cfg = {"X-Admin-Token": (TMP / "admin_token").read_text().strip(), "Content-Type": "application/json"}
            http("POST", "/admin/mcp", {"writes_enabled": True, "tools": {"add_note": True}}, http_cfg)
            allowed = await s.call_tool("add_note", {"username": "bob", "title": "x", "body": "y"})
            return init, tools, res, blocked, off, allowed


init, tools, res, blocked, off, allowed = asyncio.run(stdio())
check("stdio initialize", init.serverInfo.name == "gymbuddy")
check("stdio tools/list == 32", len(tools.tools) == 32)
check("stdio read tool", not res.isError and "bob" in res.content[0].text)
check("stdio write blocked", blocked.isError and "blocked" in blocked.content[0].text)
check("stdio disabled error", off.isError and "disabled" in off.content[0].text)
check("stdio write allowed", not allowed.isError)
log = http("GET", "/admin/mcp/log?n=10", None, {"X-Admin-Token": (TMP / "admin_token").read_text().strip()})
check("mcp log endpoint", len(log) >= 4)
logs = http("GET", "/admin/logs?n=20", None, {"X-Admin-Token": (TMP / "admin_token").read_text().strip()})["lines"]
check("log lines present", len(logs) > 0)

# ---- v0.4 planned sessions over real HTTP + stdio MCP
btok = http("POST", "/api/auth/login", {"username": "bob", "password": "bobpass1"})["token"]
BH = {"Authorization": f"Bearer {btok}"}
ts = "2026-10-06T10:00:00Z"
sy = http("POST", "/api/sync", {"device_id": "e2e", "workouts": [
    {"id": "pl", "name": "Planned", "date": "2026-10-07", "status": "planned", "updated_at": ts,
     "exercises": [{"name": "Deadlift", "weight_kg": 150, "reps": 3, "sets": 3}]},
    {"id": "dn", "name": "Done", "date": "2026-10-06", "start_at": "2026-10-06T07:00:00Z",
     "end_at": "2026-10-06T08:00:00Z", "updated_at": ts,
     "exercises": [{"name": "Row", "weight_kg": 50, "reps": 10, "sets": 3}]}]}, BH)
ws = {w["id"]: w for w in http("GET", "/api/workouts", None, BH)}
check("e2e planned round trip + derived done", ws["pl"]["status"] == "planned" and ws["pl"]["start_at"] is None
      and ws["dn"]["status"] == "done")


async def stdio2():
    params = StdioServerParameters(command=PY, args=[str(SERVER / "gymbuddy_mcp.py")], env=ENV)
    async with stdio_client(params) as (r, w):
        async with ClientSession(r, w) as s:
            await s.initialize()
            return [(await s.call_tool(n, a)).content[0].text for n, a in (
                ("list_sessions", {"username": "bob"}), ("get_progress", {"username": "bob"}),
                ("weekly_stats", {"username": "bob", "weeks": 1}), ("list_users", {}))]


ls, pg, wk, lu = asyncio.run(stdio2())
check("stdio list_sessions has statuses", '"status":"planned"' in ls and '"status":"done"' in ls)
check("stdio progress excludes planned", "deadlift" not in pg.lower() and "row" in pg.lower())
check("stdio list_users counts exclude planned", '"planned":1' in lu and '"sessions":1' in lu)

rc, out = cli("stop")
print("   ", out)
check("stop ok", rc == 0 and "stopped" in out)
rc, out = cli("status")
check("stopped after stop", rc == 1)
# MCP works while HTTP server stopped
async def stopped_read():
    params = StdioServerParameters(command=PY, args=[str(SERVER / "gymbuddy_mcp.py")], env=ENV)
    async with stdio_client(params) as (r, w):
        async with ClientSession(r, w) as s:
            await s.initialize()
            return await s.call_tool("server_status", {})
ss = asyncio.run(stopped_read())
check("mcp works with http stopped", not ss.isError and '"http_server_running":false' in ss.content[0].text)
import time
for _ in range(15):
    alive = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"], capture_output=True, text=True).stdout
    if f'"{pid}"' not in alive:
        break
    time.sleep(0.5)
check("server pid gone", f'"{pid}"' not in alive)
print("FAILED:", fails if fails else "none")
sys.exit(1 if fails else 0)
