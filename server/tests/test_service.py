"""ADDENDUM S1 tests: daily backup, autostart (fake runner + one uniquely named TEST task that is removed),
detached start surviving its parent, where/backup/autostart CLI. Temp data only; spare port 8028.
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_service.py"""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.request
import uuid
from datetime import datetime, timedelta
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbs1_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8028"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

import service  # noqa: E402

fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


def mkdb(path, n):
    c = sqlite3.connect(path)
    c.execute("create table if not exists t(x)")
    c.execute("delete from t")
    for i in range(n):
        c.execute("insert into t values (?)", (i,))
    c.commit()
    c.close()


def rows(path):
    c = sqlite3.connect(path)
    try:
        return c.execute("select count(*) from t").fetchone()[0]
    finally:
        c.close()


# ------------------------------------------------------------------ daily backup
data = TMP / "unit"
data.mkdir()
db = data / "g.db"
mkdb(db, 5)
t0 = datetime(2026, 11, 1, 9, 0, 0)
p1 = service.daily_backup(data, db, t0)
check("daily backup written, valid copy", p1 and p1.name == "gymbuddy-daily-20261101.db" and rows(p1) == 5)
check("second call same day does nothing", service.daily_backup(data, db, t0 + timedelta(hours=5)) is None)
check("no .part files left", not list((data / "backups").glob("*.part")))
manual = service.manual_backup(data, db, t0)
manual2 = service.manual_backup(data, db, t0)
check("manual backups never overwrite", manual != manual2 and manual.exists() and manual2.exists())
for i in range(1, 11):
    service.daily_backup(data, db, t0 + timedelta(days=i))
daily = sorted(f.name for f in (data / "backups").glob("gymbuddy-daily-*.db"))
check("keeps newest 7 daily", len(daily) == 7 and daily[-1] == "gymbuddy-daily-20261111.db"
      and daily[0] == "gymbuddy-daily-20261105.db")
check("pruning leaves manual backups alone", manual.exists() and manual2.exists())
info = service.list_backups(data)
check("list_backups marks daily", sum(b["daily"] for b in info) == 7 and len(info) == 9)

job = service.DailyBackupJob(data, data / "missing" / "nope.db", every_s=3600, first_delay_s=0,
                             now=lambda: t0 + timedelta(days=30))
check("failing backup is caught and reported", job.run_once() is None and job.last_error is not None)
job_ok = service.DailyBackupJob(data, db, every_s=3600, first_delay_s=0, now=lambda: t0 + timedelta(days=40))
job_ok.start()
for _ in range(40):
    if (data / "backups" / "gymbuddy-daily-20261211.db").exists():
        break
    time.sleep(0.1)
job_ok.stop()
check("background job makes the daily backup", (data / "backups" / "gymbuddy-daily-20261211.db").exists())

# ------------------------------------------------------------------ autostart with a fake runner
calls = []


class R:
    def __init__(self, rc=0, out="", err=""):
        self.returncode, self.stdout, self.stderr = rc, out, err


def fake(rc_by_verb):
    def run(a):
        calls.append(list(a))
        return rc_by_verb.get(a[1], R())
    return run


CMD = '"C:\\x\\pythonw.exe" "C:\\x\\gymbuddy_cli.py" start'
calls.clear()
ok, msg = service.autostart("on", CMD, "GymBuddy Server", fake({}), user="PC\\me")
check("on: one schtasks /Create with XML, /F, no user/password args",
      ok and len(calls) == 1 and calls[0][:3] == ["schtasks", "/Create", "/TN"]
      and "/XML" in calls[0] and "/F" in calls[0] and "/RP" not in calls[0] and "/RU" not in calls[0])
calls.clear()
captured = {}


def grab(a):
    calls.append(list(a))
    if "/XML" in a:
        captured["xml"] = Path(a[a.index("/XML") + 1]).read_bytes().decode("utf-16")
        return R(1, "", "ACCESS DENIED") if captured.get("fail") else R()
    return R()


service.autostart("on", CMD, "T", grab, user="PC\\me")
x = captured["xml"]
check("xml: logon trigger, hidden, least privilege, interactive token (no stored password), runs on battery",
      "<LogonTrigger>" in x and "<Hidden>true</Hidden>" in x and "<RunLevel>LeastPrivilege</RunLevel>" in x
      and "<LogonType>InteractiveToken</LogonType>" in x and "<DisallowStartIfOnBatteries>false" in x
      and "<Command>C:\\x\\pythonw.exe</Command>" in x
      and '<Arguments>"C:\\x\\gymbuddy_cli.py" start</Arguments>' in x)
check("temp xml removed", not Path(calls[0][calls[0].index("/XML") + 1]).exists())
captured["fail"] = True
calls.clear()
ok, msg = service.autostart("on", CMD, "T", grab, user="PC\\me")
check("xml refused -> falls back to /SC ONLOGON /RL LIMITED",
      ok and calls[-1][:4] == ["schtasks", "/Create", "/TN", "T"] and "/SC" in calls[-1]
      and "ONLOGON" in calls[-1] and "LIMITED" in calls[-1] and CMD in calls[-1])
calls.clear()
ok, msg = service.autostart("off", CMD, "T", fake({"/Query": R(1)}))
check("off when absent: says already off, deletes nothing", ok and "already OFF" in msg and len(calls) == 1)
calls.clear()
ok, msg = service.autostart("off", CMD, "T", fake({}))
check("off when present: /Delete /F", ok and calls[-1][:3] == ["schtasks", "/Delete", "/TN"] and "/F" in calls[-1]
      and "removed" in msg)
ok, msg = service.autostart("status", CMD, "T", fake({"/Query": R(1)}))
check("status off", ok and "OFF" in msg)
ok, msg = service.autostart("status", CMD, "T", fake({"/Query": R(0, "Task To Run:   " + CMD + "\n")}))
check("status on shows the command", ok and "ON" in msg and "gymbuddy_cli.py" in msg)
ok, msg = service.autostart("on", CMD, "T", fake({"/Create": R(1, "", "denied")}))
check("create failure is reported", not ok and "denied" in msg)
ex = service.autostart_explain(CMD)
check("explain text names Task Scheduler, no admin, no password",
      "Task Scheduler" in ex and "No administrator rights and no password" in ex and "hidden" in ex)

# ------------------------------------------------------------------ the CLI, dry-run autostart (touches nothing)
py = SERVER / ".venv" / "Scripts" / "python.exe"
py = str(py if py.is_file() else sys.executable)
CLI = str(SERVER / "gymbuddy_cli.py")
smoke = Path(tempfile.mkdtemp(prefix="gbs1_s_"))
env = dict(os.environ, GYMBUDDY_DATA=str(smoke), GYMBUDDY_DB=str(smoke / "s.db"), GYMBUDDY_PORT="8028",
           GYMBUDDY_BACKUP_DELAY="1", GYMBUDDY_AUTOSTART_DRYRUN="1", GYMBUDDY_AUTOSTART_TASK="GymBuddy TEST dryrun",
           PYTHONIOENCODING="utf-8")


def cli(*a):
    return subprocess.run([py, CLI, *a], env=env, capture_output=True, text=True, encoding="utf-8", timeout=90)


def show(label, p):
    print("   $ " + label + "\n   " + p.stdout.strip().replace("\n", "\n   "))


for sub in ("on", "off", "status"):
    p = cli("autostart", sub)
    show(f"gymbuddy autostart {sub}   (dry-run)", p)
    check(f"cli dry-run autostart {sub} exits 0 and only prints schtasks",
          p.returncode == 0 and (sub == "status" or "DRY-RUN would run: schtasks" in p.stdout)
          and "GymBuddy TEST dryrun" in p.stdout)
check("cli autostart rejects junk", cli("autostart", "maybe").returncode == 1)
p = cli("where")
show("gymbuddy where   (stopped)", p)
check("where: paths, port, STOPPED", p.returncode == 0 and str(SERVER) in p.stdout and str(smoke) in p.stdout
      and "8028" in p.stdout and "STOPPED" in p.stdout)
mkdb(smoke / "s.db", 3)
p = cli("backup")
show("gymbuddy backup   (server stopped -> direct online backup)", p)
check("backup works with the server stopped", p.returncode == 0 and list((smoke / "backups").glob("gymbuddy-2*.db")))
os.remove(smoke / "s.db")

# ------------------------------------------------------------------ detached start survives its parent (port 8028)
base = "http://127.0.0.1:8028"


def health():
    try:
        with urllib.request.urlopen(base + "/api/health", timeout=1.5) as r:
            return json.loads(r.read()).get("server") == "gymbuddy"
    except Exception:
        return False


def admin_get(path):
    tok = (smoke / "admin_token").read_text().strip()
    req = urllib.request.Request(base + path, headers={"X-Admin-Token": tok})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


check("port 8028 is free before the live test", not health())
try:
    # a parent python starts the server through the CLI and exits immediately
    parent = subprocess.run([py, "-c", "import subprocess,sys;"
                             "r=subprocess.run([sys.argv[1],sys.argv[2],'start'],capture_output=True,text=True);"
                             "print(r.stdout.strip());sys.exit(r.returncode)", py, CLI],
                            env=env, capture_output=True, text=True, timeout=90)
    show("gymbuddy start   (run by a parent process that then exits)", parent)
    check("start via CLI ok", parent.returncode == 0 and "started" in parent.stdout)
    time.sleep(2)
    check("server still running after its parent process exited", health())
    p = cli("where")
    show("gymbuddy where   (running)", p)
    check("where shows RUNNING and a pid", "RUNNING" in p.stdout and "pid" in p.stdout)
    st = cli("start")
    check("second start is a no-op", st.returncode == 0 and "already running" in st.stdout)
    for _ in range(60):
        if list((smoke / "backups").glob("gymbuddy-daily-*.db")):
            break
        time.sleep(0.5)
    check("server made its own daily backup", len(list((smoke / "backups").glob("gymbuddy-daily-*.db"))) == 1)
    ev = admin_get("/admin/logs?n=500")["events"]
    check("daily backup visible in the Console log", any("daily backup written" in e["msg"] for e in ev))
    p = cli("backup")
    show("gymbuddy backup   (server running)", p)
    check("backup via running server", p.returncode == 0 and "Backup written" in p.stdout)
    p = cli("backup", "--list")
    show("gymbuddy backup --list", p)
    check("backup --list shows daily + manual", p.returncode == 0 and "(daily)" in p.stdout and p.stdout.count(".db") >= 2)
    bl = admin_get("/admin/backups")
    check("GET /admin/backups", bl["keep_daily"] == 7 and len(bl["backups"]) >= 2 and bl["last_error"] is None)
    p = cli("stop")
    check("gymbuddy stop stops it", p.returncode == 0 and "stopped" in p.stdout)
    time.sleep(1)
    check("really stopped", not health())
finally:
    if health():  # started by this test on 8028 with temp data: stop only that, through its own CLI
        cli("stop")

# ------------------------------------------------------------------ one real Task Scheduler round trip, unique TEST name
if os.name == "nt":
    name = "GymBuddy-TEST-" + uuid.uuid4().hex[:8]
    harmless = f'"{py}" "{Path(__file__).resolve()}" --noop'
    try:
        ok, msg = service.autostart("on", harmless, name)
        print("   real TEST task on:", msg)
        check("real task created (per-user, no admin)", ok)
        ok2, msg2 = service.autostart("status", harmless, name)
        print("   real TEST task status:", msg2)
        check("real task status ON", ok2 and "ON" in msg2)
        q = subprocess.run(["schtasks", "/Query", "/TN", name, "/XML"], capture_output=True, text=True)
        check("real task is hidden, logon-triggered, least privilege", "<Hidden>true</Hidden>" in q.stdout
              and "LogonTrigger" in q.stdout and "InteractiveToken" in q.stdout and "HighestAvailable" not in q.stdout
              and "<Password" not in q.stdout)
    finally:
        ok3, msg3 = service.autostart("off", harmless, name)
        print("   real TEST task off:", msg3)
        gone = subprocess.run(["schtasks", "/Query", "/TN", name], capture_output=True, text=True).returncode != 0
        check("real TEST task removed", gone)

print(f"\n{'FAILED: ' + ', '.join(fails) if fails else 'ALL PASSED'}")
sys.exit(1 if fails else 0)
