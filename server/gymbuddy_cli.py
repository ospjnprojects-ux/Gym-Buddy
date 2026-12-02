"""GymBuddy command line: start/stop/status of the server, users, backup, MCP, publish.
Standard library only. Env: GYMBUDDY_PORT (default 8000), GYMBUDDY_DATA, GYMBUDDY_DB."""
import getpass
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

SERVER_DIR = Path(__file__).resolve().parent
ROOT = SERVER_DIR.parent
sys.path.insert(0, str(SERVER_DIR))
import mcp_tools as T  # noqa: E402  (stdlib only)
import service  # noqa: E402

DATA = T.DATA
PORT = int(os.environ.get("GYMBUDDY_PORT", "8000"))
BASE_URL = f"http://127.0.0.1:{PORT}"
PID_FILE = DATA / "server.pid"
VENV_PY = SERVER_DIR / ".venv" / "Scripts" / "python.exe"
PY = str(VENV_PY if VENV_PY.is_file() else sys.executable)


class CliError(Exception):
    pass


# ---------------------------------------------------------------------- http
def _req(method: str, path: str, body=None, admin=False, timeout=5, raw=False):
    headers = {}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if admin:
        try:
            headers["X-Admin-Token"] = (DATA / "admin_token").read_text(encoding="utf-8").strip()
        except OSError:
            raise CliError("admin token not found; start the server once so it can create it")
    req = urllib.request.Request(BASE_URL + path, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            payload = r.read()
    except urllib.error.HTTPError as e:
        if e.code == 403 and admin:
            raise CliError("the server refused the admin token (403)")
        detail = ""
        if e.code in (400, 404, 429):  # the server's own reason (never contains secrets: it is a fixed message)
            try:
                d = json.loads(e.read() or b"{}").get("detail")
                detail = f": {d}" if isinstance(d, str) else ""
            except Exception:
                pass
        raise CliError(f"server returned HTTP {e.code} for {path}{detail}")
    except (urllib.error.URLError, OSError):
        raise CliError(f"GymBuddy server is not running on port {PORT}. Start it with: gymbuddy start")
    return payload if raw else json.loads(payload or b"{}")


def is_running() -> bool:
    try:
        with urllib.request.urlopen(BASE_URL + "/api/health", timeout=1.5) as r:
            return json.loads(r.read()).get("server") == "gymbuddy"
    except Exception:
        return False


def _status():
    return _req("GET", "/admin/status", admin=True)


# ------------------------------------------------------------------ commands
# NO_WINDOW | DETACHED_PROCESS | NEW_PROCESS_GROUP; BREAKAWAY_FROM_JOB is tried first so the server also
# survives when the caller (the GUI, a terminal, Task Scheduler) runs inside a job object that gets closed.
_DETACH_FLAGS = 0x08000000 | 0x00000008 | 0x00000200
_BREAKAWAY = 0x01000000


def spawn_detached(extra_args=None, popen=subprocess.Popen):
    """Start the server hidden and detached (never a child of the caller). Returns the Popen."""
    env = dict(os.environ, GYMBUDDY_PORT=str(PORT))
    cmd = [PY, "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", str(PORT)] + list(extra_args or [])
    out = open(DATA / "server.out.log", "ab")
    try:
        tries = [_DETACH_FLAGS | _BREAKAWAY, _DETACH_FLAGS] if os.name == "nt" else [0]
        for i, flags in enumerate(tries):
            try:
                return popen(cmd, cwd=str(SERVER_DIR), stdin=subprocess.DEVNULL, stdout=out, stderr=out,
                             creationflags=flags, env=env, close_fds=True)
            except OSError:
                if i == len(tries) - 1:
                    raise
    finally:
        out.close()


def cmd_start(args):
    if is_running():
        print(f"GymBuddy server is already running. {_lan_line()}")
        return
    DATA.mkdir(parents=True, exist_ok=True)
    p = spawn_detached()
    PID_FILE.write_text(str(p.pid))
    for _ in range(80):
        if is_running():
            print(f"GymBuddy server started. {_lan_line()}")
            return
        if p.poll() is not None:
            raise CliError(f"server exited immediately (code {p.returncode}); see {DATA / 'server.out.log'}")
        time.sleep(0.25)
    raise CliError(f"server did not become healthy within 20s; see {DATA / 'server.out.log'}")


def _lan_line() -> str:
    try:
        return f"Open {_status()['lan_url']} (phone: type this URL into Settings)"
    except CliError:
        return f"Listening on port {PORT}."


def cmd_stop(args):
    if not is_running():
        PID_FILE.unlink(missing_ok=True)
        print("GymBuddy server is not running.")
        return
    try:
        _req("POST", "/admin/shutdown", admin=True)
    except CliError as e:
        print(f"warning: graceful shutdown failed ({e})")
    for _ in range(50):
        if not is_running():
            PID_FILE.unlink(missing_ok=True)
            print("GymBuddy server stopped.")
            return
        time.sleep(0.2)
    # fallback: ONLY the pid we recorded when starting it
    try:
        pid = int(PID_FILE.read_text().strip())
    except (OSError, ValueError):
        raise CliError("server did not stop and no pid file exists; stop it from the GUI or Task Manager")
    # a stale pid file could name an unrelated, reused PID: only kill it if it really owns our port
    owners = {ln.split()[-1] for ln in subprocess.run(["netstat", "-ano", "-p", "tcp"], capture_output=True, text=True).stdout.splitlines()
              if "LISTENING" in ln and ln.split()[1].endswith(f":{PORT}")}
    if str(pid) not in owners:
        raise CliError(f"pid file ({pid}) does not match the process listening on port {PORT}; stop it from the GUI or Task Manager")
    subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True)
    time.sleep(1)
    if is_running():
        raise CliError(f"server still running after taskkill /PID {pid}")
    PID_FILE.unlink(missing_ok=True)
    print(f"GymBuddy server stopped (forced, pid {pid}).")


def cmd_status(args):
    if not is_running():
        print("GymBuddy server: STOPPED")
        raise SystemExit(1)
    s = _status()
    print("GymBuddy server: RUNNING")
    print(f"  version   {s['version']}   uptime {s['uptime_s']}s   port {s['port']}")
    addrs = s.get("addresses") or [{"kind": "lan", "url": s["lan_url"]}]
    for a in addrs:
        label = {"lan": "  Wi-Fi", "public": "  Public", "tunnel": "  Tunnel"}.get(a["kind"], "  Anywhere")
        print(label.ljust(12) + a["url"] + ("   (no app needed)" if a["kind"] == "public" else ""))
    if not any(a["kind"] in ("tailscale", "public", "tunnel") for a in addrs):
        st = (s.get("tailscale") or {}).get("state", "unknown")
        print(f"  Anywhere    not available (Tailscale: {st.replace('_', ' ')})")
    print(f"  devices   {s['devices_connected']} connected")
    m = s["mcp"]
    print(f"  MCP       {'on' if m['enabled'] else 'off'}, writes {'on' if m['writes_enabled'] else 'off'}")
    print(f"  APK       {'published ' + s['apk']['version'] if s['apk']['published'] else 'not published'}")


def cmd_qr(args):
    via = "lan"
    if "--via" in args and args.index("--via") + 1 < len(args):
        via = args[args.index("--via") + 1].lower()
    if via not in ("lan", "tailscale", "public", "tunnel"):
        raise CliError("usage: gymbuddy qr [--via lan|tailscale|public|tunnel]")
    try:
        png = _req("GET", "/qr.png?via=" + via, raw=True)
    except CliError as e:
        if via == "public" and "404" in str(e):
            raise CliError("no public address is active (run: tailscale funnel --bg %d)" % PORT)
        raise
    path = DATA / "qr.png"
    path.write_bytes(png)
    print(f"Saved {path}")
    if os.name == "nt":
        os.startfile(str(path))  # noqa


TUNNEL_WAIT_S = float(os.environ.get("GYMBUDDY_TUNNEL_WAIT", "45"))
TUNNEL_NOTE = "The address changes every time the tunnel starts. Anyone who has it can reach the app (not the admin pages)."


def _tunnel_line(t: dict) -> str:
    if t["state"] == "running":
        return f"Tunnel: RUNNING at {t['url']}" + chr(10) + TUNNEL_NOTE
    if t["state"] == "starting":
        return "Tunnel: STARTING (waiting for an address)"
    if t["state"] == "error":
        return f"Tunnel: ERROR - {t['error']}"
    return "Tunnel: STOPPED" + ("" if t["installed"] else " (cloudflared.exe is not installed; see tools/cloudflared)")


def cmd_tunnel(args):
    """gymbuddy tunnel start|stop|status: a Cloudflare quick tunnel to this server (address changes each start)."""
    sub = args[0] if args else "status"
    if sub not in ("start", "stop", "status") or len(args) > 1:
        raise CliError("usage: gymbuddy tunnel start | stop | status")
    if sub == "status":
        t = _req("GET", "/admin/tunnel", admin=True)
    elif sub == "stop":
        t = _req("POST", "/admin/tunnel/stop", admin=True, timeout=20)
    else:
        t = _req("POST", "/admin/tunnel/start", admin=True, timeout=20)
        end = time.time() + TUNNEL_WAIT_S
        while t["state"] == "starting" and time.time() < end:
            time.sleep(0.5)
            t = _req("GET", "/admin/tunnel", admin=True)
    print(_tunnel_line(t))
    if t["state"] == "error" or (sub == "start" and t["state"] != "running"):
        raise SystemExit(1)


def _find_user(name: str) -> dict:
    for u in _req("GET", "/admin/users", admin=True):
        if u["username"] == name.strip().lower():
            return u
    raise CliError(f"no such user: {name}")


def cmd_users(args):
    sub = args[0] if args else "list"
    if sub == "list":
        rows = _req("GET", "/admin/users", admin=True)
        if not rows:
            print("No users yet.")
        for u in rows:
            print(f"{u['username']:<20} sessions {u['sessions']:<4} routines {u['routines']:<3} "
                  f"notes {u['notes']:<4} last seen {u['last_seen'] or '-':<26}"
                  f"{' DISABLED' if u['disabled'] else ''}")
    elif sub == "reset-password" and len(args) == 2:
        u = _find_user(args[1])
        pw = getpass.getpass("New password: ")
        if pw != getpass.getpass("Repeat: "):
            raise CliError("passwords do not match")
        _req("POST", f"/admin/users/{u['id']}/reset-password", {"password": pw}, admin=True)
        print(f"Password reset for {u['username']}; their phone must log in again.")
    elif sub in ("disable", "enable") and len(args) == 2:
        u = _find_user(args[1])
        _req("POST", f"/admin/users/{u['id']}/disabled", {"disabled": sub == "disable"}, admin=True)
        print(f"{u['username']} {sub}d.")
    elif sub == "delete" and len(args) in (2, 3) and (len(args) == 2 or args[2] == "--yes"):
        u = _find_user(args[1])
        print(f"This permanently deletes the account {u['username']} and everything tied to it: logins and devices,")
        print("synced data, feedback and voice notes, the encrypted backup, problem reports, food name answers,")
        print("and the same rows inside the database backups. Shared product data stays (it is anonymous).")
        if len(args) == 2 and input("Type DELETE to continue: ").strip() != "DELETE":
            print("Cancelled; nothing deleted.")
            return
        r = _req("POST", f"/admin/users/{u['id']}/delete", {"confirm": "DELETE"}, admin=True, timeout=300)
        rows = sum(r["deleted"].values())
        b = r["backups"]
        print(f"Deleted {u['username']}: {rows} rows, {r['files']['media'] + r['files']['vault']} files, "
              f"{b['cleaned']} of {b['checked']} backups cleaned" + (f", {b['failed']} could not be cleaned" if b["failed"] else ""))
    else:
        raise CliError("usage: gymbuddy users list | reset-password <name> | disable <name> | enable <name> | delete <name> [--yes]")


def _pid_from_file():
    try:
        return int(PID_FILE.read_text().strip())
    except (OSError, ValueError):
        return None


def cmd_where(args):
    """gymbuddy where: code path, data path, port and process id (works whether or not the server runs)."""
    running = is_running()
    pid = None
    if running:
        try:
            pid = _req("GET", "/admin/stats", admin=True)["pid"]
        except (CliError, KeyError):
            pid = _pid_from_file()
    print(f"  code      {SERVER_DIR}")
    print(f"  data      {DATA}")
    print(f"  database  {T.DB_PATH}")
    print(f"  port      {PORT}")
    print(f"  server    {'RUNNING' if running else 'STOPPED'}" + (f"   pid {pid}" if pid else ""))
    if not running and _pid_from_file():
        print(f"  (old pid file names {_pid_from_file()}; that process is not serving port {PORT})")


def _autostart_task() -> str:
    return os.environ.get("GYMBUDDY_AUTOSTART_TASK") or service.DEFAULT_TASK


def cmd_autostart(args):
    """gymbuddy autostart on|off|status: start the server (hidden) when you sign in to Windows. Off by default."""
    sub = args[0] if args else "status"
    if sub not in ("on", "off", "status") or len(args) > 1:
        raise CliError("usage: gymbuddy autostart on | off | status")
    command = service.autostart_command(SERVER_DIR / ".venv", Path(__file__).resolve())
    task = _autostart_task()
    runner = service._run
    if os.environ.get("GYMBUDDY_AUTOSTART_DRYRUN") == "1":  # print what would run; touch nothing
        def runner(a):  # noqa: F811
            print("DRY-RUN would run: " + " ".join(a))
            return subprocess.CompletedProcess(a, 0 if sub != "status" else 1, "", "")
    elif os.name != "nt":
        raise CliError("autostart uses Windows Task Scheduler and is only available on Windows")
    if sub == "on":
        print(service.autostart_explain(command, task))
    ok, msg = service.autostart(sub, command, task, runner)
    print(msg)
    if not ok:
        raise SystemExit(1)


def cmd_backup(args):
    """gymbuddy backup [--list]: a timestamped database backup in <data>/backups (works even if the server is stopped).
    The server also makes one automatic backup per day (gymbuddy-daily-YYYYMMDD.db, newest 7 kept)."""
    if "--list" in args:
        rows = service.list_backups(DATA)
        print(f"{len(rows)} backup(s) in {DATA / 'backups'}")
        for b in rows:
            print(f"  {b['name']:<36}{b['bytes'] / 1024:>9.0f} KB  {b['modified']}" + ("  (daily)" if b["daily"] else ""))
        return
    if is_running():
        print("Backup written:", _req("POST", "/admin/backup", admin=True, timeout=60)["path"])
        return
    if not T.DB_PATH.is_file():
        raise CliError(f"no database at {T.DB_PATH}")
    print("Backup written:", service.manual_backup(DATA, T.DB_PATH))


def cmd_purge(args):
    """gymbuddy purge [--user NAME] [--yes]: delete synced data (keeps users, feedback + voice, products)."""
    user, yes, i = None, False, 0
    while i < len(args):
        if args[i] == "--yes":
            yes = True
        elif args[i] == "--user" and i + 1 < len(args):
            user = args[i + 1]
            i += 1
        else:
            raise CliError("usage: gymbuddy purge [--user NAME] [--yes]")
        i += 1
    uid = _find_user(user)["id"] if user else None
    pv = _req("GET", "/admin/purge/preview" + (f"?user_id={uid}" if uid else ""), admin=True, timeout=60)
    who = f"user {user.strip().lower()}" if user else "ALL users"
    print(f"This will permanently delete the synced data of {who} (no backup is made):")
    for t, n in pv["counts"].items():
        print(f"  {t:<10}{n}")
    print(f"  media files on disk: {pv['media_files']}")
    print("Kept: accounts, logins, feedback and its voice notes, the shared product database.")
    if not yes:
        if input("Type YES to continue: ").strip() != "YES":
            print("Cancelled; nothing deleted.")
            return
    r = _req("POST", "/admin/purge", {"scope": "user" if uid else "all", "user_id": uid, "confirm": True},
             admin=True, timeout=300)
    print("Deleted:", ", ".join(f"{t} {n}" for t, n in r["deleted"].items()), f"; media files {r['media_files']}")


def _mcp_snippets() -> str:
    py, script = str(VENV_PY), str(SERVER_DIR / "gymbuddy_mcp.py")
    cfg = {"mcpServers": {"gymbuddy": {"command": py, "args": [script]}}}
    return ("Claude Desktop (claude_desktop_config.json):\n" + json.dumps(cfg, indent=2) +
            f'\n\nClaude Code:\nclaude mcp add gymbuddy -- "{py}" "{script}"')


def cmd_mcp(args):
    sub = args[0] if args else "status"
    if sub == "status":
        c = T.read_config()
        print(f"MCP is {'ON' if c['enabled'] else 'OFF'}; write tools {'ON' if c['writes_enabled'] else 'OFF'}")
        for t, v in c["tools"].items():
            print(f"  {t:<16}{'on' if v else 'off'}{'  (write)' if t in T.WRITE_TOOLS else ''}")
    elif sub in ("on", "off"):
        T.update_config({"enabled": sub == "on"})
        print(f"MCP turned {sub}.")
    elif sub == "config":
        print(_mcp_snippets())
    else:
        raise CliError("usage: gymbuddy mcp status | on | off | config")


def cmd_publish(args):
    ps1 = ROOT / "scripts" / "publish-apk.ps1"
    if not ps1.is_file():
        raise CliError(f"{ps1} not found")
    rc = subprocess.call(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ps1)] + args)
    if rc:
        raise SystemExit(1)


def cmd_serve(args):
    env = dict(os.environ, GYMBUDDY_PORT=str(PORT))
    rc = subprocess.call([PY, "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", str(PORT)],
                         cwd=str(SERVER_DIR), env=env)
    raise SystemExit(rc)


def _opt(args, name, default=None):
    """--name value (or -n value); returns the value or default."""
    for i, a in enumerate(args):
        if a == name and i + 1 < len(args):
            return args[i + 1]
    return default


def _fmt_event(e):
    return f"{e['ts'][11:23]} {e['level']:<5} {e['cat']:<6} {e['msg']}"


def cmd_logs(args):
    n = int(_opt(args, "-n", 100) or 100)
    q = f"?n={max(1, min(n, 2000))}&level={_opt(args, '--level', 'INFO')}"
    if _opt(args, "--cat"):
        q += "&cat=" + _opt(args, "--cat")
    if _opt(args, "--grep"):
        q += "&q=" + urllib.parse.quote(_opt(args, "--grep"))
    j = _req("GET", "/admin/logs" + q, admin=True)
    for e in j["events"]:
        print(_fmt_event(e))
    if "--follow" in args or "-f" in args:
        nxt = j["next_seq"]
        base = q.split("&", 1)[1]
        try:
            while True:
                time.sleep(1.5)
                j = _req("GET", f"/admin/logs?n=2000&since={nxt}&{base}", admin=True)
                nxt = j["next_seq"]
                for e in j["events"]:
                    print(_fmt_event(e), flush=True)
        except KeyboardInterrupt:
            pass


def cmd_errors(args):
    rows = _req("GET", "/admin/errors", admin=True)
    shown = [e for e in rows["errors"] if "--all" in args or not e["acked"]]
    if not shown:
        print("No errors." if not rows["errors"] else f"No unacknowledged errors ({len(rows['errors'])} acknowledged; use --all).")
        return
    print(f"{rows['unacked']} unacknowledged, {len(rows['errors'])} total")
    for e in shown:
        print(f"[{e['id']}] x{e['count']}{' (acked)' if e['acked'] else ''}  {e['route'] or '-'}  {e['status']}")
        print(f"    first {e['first_seen']}  last {e['last_seen']}")
        print(f"    {e['message']}")
    if len(shown) == 1 or _opt(args, "--id"):
        eid = _opt(args, "--id") or shown[0]["id"]
        print(_req("GET", f"/admin/errors/{eid}", admin=True).get("trace", ""))


def cmd_stats(args):
    s = _req("GET", "/admin/stats", admin=True)
    h = s["host"]
    print(f"GymBuddy server pid {s['pid']}   uptime {s['uptime_s']}s   threads {s['threads']}")
    print(f"  process   cpu {s['cpu_pct']}%   memory {s['rss_mb']} MB")
    print(f"  data      db {s['db_mb']} MB   vault {s['vault_mb']} MB   media {s['media_mb']} MB   disk free {s['disk_free_gb']} GB")
    print(f"  host      cpu {h['cpu_pct']}%   ram {h['ram_used_gb']}/{h['ram_total_gb']} GB")
    print(f"  devices   {s['devices_connected']} connected")


def cmd_review(args):
    """Food name-check answers from the phone: gymbuddy review [--item ID] [--field name_te|fact] [--export file.json]"""
    q = []
    if _opt(args, "--item"):
        q.append("item_id=" + urllib.parse.quote(_opt(args, "--item")))
    if _opt(args, "--field"):
        q.append("field=" + urllib.parse.quote(_opt(args, "--field")))
    j = _req("GET", "/admin/food/review" + ("?" + "&".join(q) if q else ""), admin=True)
    out = _opt(args, "--export")
    if out:
        Path(out).write_bytes((json.dumps(j, ensure_ascii=False, indent=1) + "\n").encode("utf-8"))
        print(f"Exported {len(j['items'])} items ({j['answers']} answers, {j['users']} users) to {out}")
        return
    print(f"{j['answers']} answers from {j['users']} user(s), {len(j['items'])} item(s)")
    for it in j["items"]:
        c = it["counts"]
        line = f"  {it['item_id']:<24} {it['field']:<8} correct {c['correct']}  wrong {c['wrong']}  unsure {c['unsure']}"
        if it["suggestions"]:
            line += "  -> " + ", ".join(f"{s['text']} x{s['count']}" for s in it["suggestions"][:3])
        if it["notes"]:
            line += "  note: " + "; ".join(n["text"] for n in it["notes"][:2])
        try:
            print(line)
        except UnicodeEncodeError:  # legacy Windows console: show the line safely, use --export for exact text
            print(line.encode("ascii", "replace").decode())


# ------------------------------------------------- control layer (ADDENDUM C1): operators, devices, remote, audit
def _read_password(args, prompt="Password for the operator: ") -> str:
    """--password-stdin reads one line from stdin (scripts, tests); otherwise a hidden prompt asked twice.
    The password is only ever sent to the loopback admin API and is never printed."""
    if "--password-stdin" in args:
        return sys.stdin.readline().rstrip("\r\n")
    pw = getpass.getpass(prompt)
    if pw != getpass.getpass("Repeat: "):
        raise CliError("passwords do not match")
    return pw


def cmd_operator(args):
    """gymbuddy operator add <name> [--password-stdin] | list | disable <name> | enable <name>
    Operators are the people who may pair a control panel. Created here (loopback + admin token), never remotely."""
    sub = args[0] if args else "list"
    if sub == "add" and len(args) >= 2 and not args[1].startswith("-"):
        pw = _read_password(args[2:])
        o = _req("POST", "/admin/operators", {"name": args[1], "password": pw}, admin=True, timeout=30)
        print(f"Operator {o['name']} created. Next: gymbuddy devices pair")
    elif sub == "list":
        rows = _req("GET", "/admin/operators", admin=True)
        if not rows:
            print("No operators yet. Create the first one with: gymbuddy operator add <name>")
        for o in rows:
            state = "DISABLED" if o["disabled"] else ("LOCKED until " + o["locked_until"] if o["locked_until"] and
                                                       o["locked_until"] > time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime())
                                                       else "ok")
            print(f"{o['name']:<24} created {o['created_at'][:19]}   failed logins {o['failed_count']:<3} {state}")
    elif sub in ("disable", "enable") and len(args) == 2:
        o = _req("POST", f"/admin/operators/{args[1]}/disabled", {"disabled": sub == "disable"}, admin=True)
        print(f"Operator {o['name']} {sub}d.")
    else:
        raise CliError("usage: gymbuddy operator add <name> [--password-stdin] | list | disable <name> | enable <name>")


def _dev_line(d: dict) -> str:
    lv = d["level"] or f"({d['requested_level']} requested)"
    return (f"{d['id']}  {d['name'][:22]:<22} {d['operator']:<14} {d['status']:<9} {lv:<22} "
            f"seen {d['last_seen_at'][:19] if d['last_seen_at'] else '-'}")


def cmd_devices(args):
    """gymbuddy devices list | pair [--qr] | approve <id> [--level watch|control|full] | revoke <id>
    (control clients: the Windows panel, later Android and a web page; not the phones' app logins)."""
    sub = args[0] if args else "list"
    if sub == "list":
        rows = _req("GET", "/admin/control/panels", admin=True)
        if not rows:
            print("No control devices yet. Pair one with: gymbuddy devices pair")
        for d in rows:
            print(_dev_line(d))
    elif sub == "pair":
        j = _req("POST", "/admin/control/pairing", admin=True, timeout=30)
        print(f"Pairing code: {j['code']}   (valid for {j['expires_in_s'] // 60} minutes, single use)")
        print("Enter it in the control panel together with an operator name and password.")
        for a in j["addresses"]:
            print(f"  address   {a}")
        if "--qr" in args:
            try:
                import qrcode
                path = DATA / "pairing-qr.png"
                qrcode.make(j["qr_payload"]).save(str(path))
                print(f"QR image saved: {path} (it contains the code; delete it after pairing)")
            except ImportError:
                print("(the qrcode package is not installed in this Python; use the code above)")
    elif sub == "approve" and len(args) >= 2 and not args[1].startswith("-"):
        lv = _opt(args, "--level")
        d = _req("POST", f"/admin/control/panels/{args[1]}/approve", {"level": lv} if lv else {}, admin=True)
        print(f"Approved {d['name']} at level {d['level']}. The device collects its token the next time it asks.")
    elif sub == "revoke" and len(args) == 2:
        d = _req("POST", f"/admin/control/panels/{args[1]}/revoke", admin=True)
        print(f"Device {d['name']} ({d['id']}) revoked; it is refused from now on.")
    else:
        raise CliError("usage: gymbuddy devices list | pair [--qr] | approve <id> [--level watch|control|full] | revoke <id>")


def _remote_lines(s: dict) -> str:
    return (f"Remote control: {'ON' if s['remote_control_enabled'] else 'OFF'}"
            + ("  (control panels outside this PC are accepted)" if s["remote_control_enabled"] else "  (only this PC)")
            + f"\nLAN plain http: {'allowed' if s['allow_lan_http'] else 'off'}  (home Wi-Fi without https)")


def cmd_remote(args):
    """gymbuddy remote on | off | status | lan-http on|off. Default OFF. Changed only from this PC (loopback)."""
    sub = args[0] if args else "status"
    if sub in ("on", "off") and len(args) == 1:
        s = _req("POST", "/admin/control/settings", {"remote_control_enabled": sub == "on"}, admin=True)
    elif sub == "lan-http" and len(args) == 2 and args[1] in ("on", "off"):
        s = _req("POST", "/admin/control/settings", {"allow_lan_http": args[1] == "on"}, admin=True)
    elif sub == "status" and len(args) == 1:
        s = _req("GET", "/admin/control/settings", admin=True)
    else:
        raise CliError("usage: gymbuddy remote on | off | status | lan-http on|off")
    print(_remote_lines(s))


def cmd_audit(args):
    """gymbuddy audit [-n 50]: what control devices did (time, device, operator, call, status, where from). No bodies."""
    n = max(1, min(int(_opt(args, "-n", 50) or 50), 500))
    rows = _req("GET", f"/admin/control/audit?n={n}", admin=True)["audit"]
    if not rows:
        print("No control calls yet.")
    for r in reversed(rows):
        print(f"{r['ts'][:19]}  {(r['device'] or '-')[:20]:<20} {(r['operator'] or '-'):<12} {r['method']:<5}"
              f"{r['route']:<34} {r['status']}  {r['client_kind']}")


def _labels_offline(barcode=None) -> dict:
    """Server stopped: the label status is read straight from the files (queue + label.json); nothing is changed."""
    import labels
    return labels.status_from_files(barcode)


def _job_line(j: dict) -> str:
    when = (j.get("finished_at") or j.get("started_at") or j.get("created_at") or "")[:19]
    extra = j.get("reason") or j.get("note") or ""
    return f"  {j['id']}  {j['kind']:<6} {j['barcode']:<14} {j['state']:<8} {when}  {extra}".rstrip()


def _labels_status_print(s: dict) -> None:
    st = s["settings"]
    ram = s["free_ram_mb"]
    print(f"Label reader: runner {s['runner']}   engine {'found' if s['engine']['found'] else 'NOT FOUND'}   "
          f"free RAM {ram if ram is not None else '?'} MB (a job needs {st['min_free_mb_read']} MB to read, "
          f"{st['min_free_mb_cutout']} MB for a cut-out)")
    if s["engine"].get("python"):
        print(f"  engine python  {s['engine']['python']}")
    print(f"  auto-queue on upload: {'on' if st['auto_queue'] else 'off'}   timeout {st['timeout_s']} s   "
          f"priority {st['priority']}")
    c = s["counts"]
    print(f"Queue: {c['queued']} queued, {c['running']} running")
    for j in s["queue"]:
        print(_job_line(j))
    if s["recent"]:
        print("Recent:")
        for j in s["recent"][:10]:
            print(_job_line(j))
    p = s["products"]
    print(f"Products: {p['with_label_photos']} with label photos, {p['read_ready']} read, {p['read_failed']} failed, "
          f"{p['cutout_ready']} with a clean photo")
    if p["barcode_mismatch"]:
        print("  barcode on the label differs from the stored one: " + ", ".join(p["barcode_mismatch"])
              + "  (see: gymbuddy labels show <barcode>)")


def _fmt(v) -> str:
    return "-" if v is None else f"{v:g}" if isinstance(v, (int, float)) else str(v)


def _labels_show_print(r: dict) -> None:
    lab = r.get("label")
    print(f"Product {r['barcode']}   photos: " + (", ".join(k for k, v in r["photos"].items() if v) or "none") +
          f"   cut-out: {'yes' if r['has_cutout'] else 'no'}   clean photo: {'yes' if r['has_clean'] else 'no'}")
    if not lab:
        print("Not read yet. Queue it with: gymbuddy labels read " + r["barcode"])
        return
    print(f"State: {lab.get('state')}" + (f"   reason: {lab['reason']}" if lab.get("reason") else "")
          + (f"   read at {lab['read_at'][:19]}" if lab.get("read_at") else ""))
    eng = lab.get("engine") or {}
    if eng:
        t = lab.get("timings") or {}
        print(f"Engine: {eng.get('name')} {eng.get('version')} {eng.get('model')}   total {t.get('total_s')} s, "
              f"model load {t.get('model_load_s')} s, peak {t.get('peak_mb')} MB")
    m = lab.get("merged")
    if m:
        roles = list((lab.get("photos") or {}).keys())
        print(f"\n{'field':<18}{'merged':>10}" + "".join(f"{r_:>13}" for r_ in roles))
        fields = list(dict.fromkeys(list(m["nutrition"]) + [c_["field"] for c_ in m.get("conflicts", [])] +
                                    [f for r_ in roles for f in lab["photos"][r_].get("nutrition", {})]))
        for f in fields:
            per = "".join(f"{_fmt(lab['photos'][r_].get('nutrition', {}).get(f)):>13}" for r_ in roles)
            print(f"{f:<18}{_fmt(m['nutrition'].get(f)):>10}{per}")
        for c_ in m.get("conflicts", []):
            print(f"  conflict {c_['field']}: the photos disagree and neither passes the checks: left empty")
        bad = [c_ for c_ in m.get("checks", []) if c_["ok"] is False]
        print("Self-checks: " + ("all passed" if not bad else
                                 "; ".join(f"FAILED {c_['check']} ({c_['detail']})" for c_ in bad)))
        if m.get("serving"):
            print("Serving: " + ", ".join(f"{k} {v}" for k, v in m["serving"].items()))
        print(f"Ingredients ({len(m.get('ingredients') or [])}): " + ("; ".join(m.get("ingredients") or []) or "-"))
        print("Additives: " + (", ".join(m.get("additives") or []) or "-"))
        print("Allergens: " + (", ".join(m.get("allergens") or []) or "-"))
    bc = lab.get("barcode_check")
    if bc and bc.get("note"):
        print(("WARNING " if bc.get("mismatch") else "") + "Barcode: " + bc["note"])
    if lab.get("result") == "second_opinion":
        print(f"\nSecond opinion (stored values come from {lab['user_confirmed'].get('source')}; never overwritten):")
        for k, v in (lab.get("comparison") or {}).items():
            print(f"  {k:<8} stored {_fmt(v['stored']):>8}   server {_fmt(v['server']):>8}   {v['verdict']}")
    cut = lab.get("cutout")
    if cut:
        print(f"Cut-out: {cut.get('state')}" + (f" ({cut['reason']})" if cut.get("reason") else ""))


def cmd_labels(args):
    """gymbuddy labels status | read [<barcode>|--all] | cutout [<barcode>|--all] | show <barcode>
    Reads label photos / makes clean product photos on this laptop, one job at a time, only with enough free RAM."""
    sub = args[0] if args else "status"
    if sub == "status" and len(args) <= 1:
        try:
            s = _req("GET", "/admin/labels", admin=True)
        except CliError as e:
            if "not running" not in str(e):
                raise
            print("(server not running: read from the files; jobs run only while the server runs)")
            s = _labels_offline()
        _labels_status_print(s)
    elif sub in ("read", "cutout") and len(args) == 2:
        body = {"all": True} if args[1] == "--all" else {"barcode": args[1]}
        j = _req("POST", f"/admin/labels/{sub}", body, admin=True)
        what = "label reading" if sub == "read" else "cut-out"
        print(f"Queued {len(j['queued'])} {what} job(s)" + (": " + ", ".join(j["queued"]) if j["queued"] else ""))
        if j["already_queued"]:
            print("Already in the queue: " + ", ".join(j["already_queued"]))
        for s_ in j["skipped"]:
            print(f"Skipped {s_['barcode']}: {s_['reason']}")
        if j["queued"]:
            print("They run one at a time when the laptop has enough free memory. Watch: gymbuddy labels status")
    elif sub == "accuracy" and len(args) == 1:
        import reports
        try:
            a = _req("GET", "/admin/label-corrections/accuracy", admin=True, timeout=30)
        except CliError as e:
            if "not running" not in str(e):
                raise
            print("(server not running: read from the database file, read-only)")
            a = _offline(reports.accuracy)
        _safe_print(reports.accuracy_text(a))
    elif sub == "show" and len(args) == 2:
        try:
            r = _req("GET", f"/admin/labels/{urllib.parse.quote(args[1])}", admin=True)
        except CliError as e:
            if "not running" not in str(e):
                raise
            try:
                r = _labels_offline(args[1])["product"]
            except (ValueError, LookupError) as e2:
                raise CliError(str(e2))
        _labels_show_print(r)
    else:
        raise CliError("usage: gymbuddy labels status | read [<barcode>|--all] | cutout [<barcode>|--all] | show <barcode>"
                       " | accuracy")


# ------------------------------------------------- D2: problem reports from the phones
def _safe_print(text: str) -> None:
    try:
        print(text, end="" if text.endswith("\n") else "\n")
    except UnicodeEncodeError:  # legacy Windows console
        print(text.encode("ascii", "replace").decode(), end="" if text.endswith("\n") else "\n")


def _offline(fn, *a, **kw):
    """Server stopped: run fn(connection, ...) on a READ-ONLY connection to the database file."""
    import reports
    try:
        c = reports.open_ro()
    except FileNotFoundError:
        raise CliError(f"no database at {T.DB_PATH}")
    try:
        return fn(c, *a, **kw)
    finally:
        c.close()


def _live_or_offline(path: str, fn, *a, **kw):
    try:
        return _req("GET", path, admin=True, timeout=30)
    except CliError as e:
        if "not running" not in str(e):
            raise
        print("(server not running: read from the database file, read-only)")
        return _offline(fn, *a, **kw)


def _report_line(g: dict) -> str:
    return (f"[{g['id']}] {g['kind']:<6} x{g['count']:<4} {g['error_type'] or '-'}"
            + ("  (acked)" if g["acked"] else "")
            + f"\n    last {g['last_seen'][:19]}  first {g['first_seen'][:19]}  devices {g['devices']}  "
              f"versions {', '.join(g['app_versions']) or '-'}  screen {g['screen'] or '-'}"
            + f"\n    {g['message'] or '-'}")


def cmd_reports(args):
    """gymbuddy reports [--all] | show <id> | ack <id|--all> | export [--all]
    Problem reports the phones sent (no user content; redacted by the server). Kept 90 days."""
    import reports
    sub = args[0] if args and not args[0].startswith("-") else "list"
    rest = args[1:] if args and not args[0].startswith("-") else args
    if sub == "list" and set(rest) <= {"--all"}:
        j = _live_or_offline("/admin/reports", reports.list_view)
        shown = [g for g in j["reports"] if "--all" in rest or not g["acked"]]
        if not shown:
            _safe_print("No problem reports." if not j["reports"] else
                        f"No unacknowledged problem reports ({len(j['reports'])} acknowledged; use --all).")
            return
        _safe_print(f"{j['unacked']} unacknowledged, {j['total']} total (kept {j['retention_days']} days)")
        for g in shown:
            _safe_print(_report_line(g))
    elif sub == "show" and len(rest) == 1:
        rid = rest[0].strip().lower()
        try:
            d = _req("GET", f"/admin/reports/{urllib.parse.quote(rid)}", admin=True)
        except CliError as e:
            if "not running" not in str(e):
                raise
            print("(server not running: read from the database file, read-only)")
            d = _offline(lambda c: reports.detail(c, rid) if reports.tables_ready(c) else None)
            if d is None:
                raise CliError(f"no such report: {rid}")
        _safe_print(_report_line(d))
        _safe_print(f"    fingerprint {d['fingerprint']}")
        for k, label in (("android_versions", "android"), ("device_models", "devices"), ("screens", "screens")):
            _safe_print(f"    {label:<9}" + ", ".join(f"{x['value']} x{x['count']}" for x in d.get(k) or []))
        mem = d.get("memory") or {}
        if mem.get("free_mb") is not None:
            _safe_print(f"    memory   {mem['free_mb']} MB free of {mem.get('total_mb') or '?'} MB")
        _safe_print("stack (latest):\n" + ("\n".join("    " + ln for ln in (d.get("stack") or "-").splitlines())))
        if d.get("breadcrumbs"):
            _safe_print("breadcrumbs (oldest first):")
            for b in d["breadcrumbs"]:
                _safe_print(f"    {(b.get('t') or '-')[:19]}  {b['kind']:<10} {b['name']}")
        _safe_print("last occurrences:")
        for o in d.get("occurrences") or []:
            _safe_print(f"    {o['occurred_at'][:19]}  {o['app_version'] or '-'} ({o['build'] if o['build'] is not None else '-'})"
                        f"  android {o['android'] or '-'}  {o['device_model'] or '-'}  {o['screen'] or '-'}")
    elif sub == "ack" and len(rest) == 1:
        try:
            if rest[0] == "--all":
                j = _req("POST", "/admin/reports/ack_all", admin=True)
                print(f"Acknowledged {j['acked']} group(s).")
            else:
                _req("POST", f"/admin/reports/{urllib.parse.quote(rest[0].strip().lower())}/ack", admin=True)
                print(f"Acknowledged {rest[0]}. A new report of the same problem opens it again.")
        except CliError as e:
            if "not running" in str(e):
                raise CliError("acknowledging needs the running server (gymbuddy start); reading works without it")
            raise
    elif sub == "export" and set(rest) <= {"--all"}:
        try:
            text = _req("GET", "/admin/reports/export" + ("?all=true" if "--all" in rest else ""), admin=True, timeout=30)["text"]
        except CliError as e:
            if "not running" not in str(e):
                raise
            text = _offline(reports.export_text, include_acked="--all" in rest)
        _safe_print(text)
    else:
        raise CliError("usage: gymbuddy reports [--all] | show <id> | ack <id|--all> | export [--all]")


COMMANDS = {"start": cmd_start, "stop": cmd_stop, "status": cmd_status, "qr": cmd_qr, "tunnel": cmd_tunnel, "users": cmd_users,
            "backup": cmd_backup, "where": cmd_where, "autostart": cmd_autostart, "purge": cmd_purge, "mcp": cmd_mcp, "publish": cmd_publish, "serve": cmd_serve,
            "logs": cmd_logs, "errors": cmd_errors, "stats": cmd_stats, "review": cmd_review,
            "operator": cmd_operator, "devices": cmd_devices, "remote": cmd_remote, "audit": cmd_audit,
            "labels": cmd_labels, "reports": cmd_reports}
USAGE = "usage: gymbuddy {" + "|".join(COMMANDS) + "} [args]"


def main(argv) -> int:
    if not argv or argv[0] in ("-h", "--help", "help") or argv[0] not in COMMANDS:
        print(USAGE)
        return 0 if argv and argv[0] in ("-h", "--help", "help") else 1
    try:
        COMMANDS[argv[0]](argv[1:])
    except CliError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
