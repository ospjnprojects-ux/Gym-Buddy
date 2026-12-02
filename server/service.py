"""Background-service helpers (ADDENDUM S1): daily database backup and start-with-Windows (Task Scheduler).
Standard library only. Nothing here writes outside the data directory except the per-user scheduled task,
which is created and removed only through schtasks.exe (no admin rights, no passwords)."""
import getpass
import logging
import os
import re
import subprocess
import tempfile
import threading
from datetime import datetime
from pathlib import Path
from typing import Callable, List, Optional, Tuple
from xml.sax.saxutils import escape

import db as _DB

log = logging.getLogger("gymbuddy")

KEEP_DAILY = 7
DAILY_RE = re.compile(r"^gymbuddy-daily-\d{8}\.db$")
DEFAULT_TASK = "GymBuddy Server"


# ------------------------------------------------------------------- backups
def _online_backup(db_path: Path, dest: Path) -> None:
    """SQLite online backup (safe while the server is writing). Written to .part, then renamed."""
    part = dest.with_name(dest.name + ".part")
    part.unlink(missing_ok=True)
    _DB.backup(db_path, part)
    os.replace(part, dest)


def manual_backup(data_dir: Path, db_path: Path, now: Optional[datetime] = None) -> Path:
    """`gymbuddy backup`: a timestamped copy in <data>/backups. Never pruned."""
    now = now or datetime.now()
    d = Path(data_dir) / "backups"
    d.mkdir(parents=True, exist_ok=True)
    stamp = now.strftime("%Y%m%d-%H%M%S")
    dest, n = d / f"gymbuddy-{stamp}.db", 1
    while dest.exists():
        dest = d / f"gymbuddy-{stamp}-{n}.db"
        n += 1
    _online_backup(Path(db_path), dest)
    return dest


def list_backups(data_dir: Path) -> List[dict]:
    d = Path(data_dir) / "backups"
    out = []
    if d.is_dir():
        for f in sorted(d.glob("gymbuddy-*.db")):
            st = f.stat()
            out.append({"name": f.name, "bytes": st.st_size, "daily": bool(DAILY_RE.match(f.name)),
                        "modified": datetime.fromtimestamp(st.st_mtime).isoformat(timespec="seconds")})
    return out


def daily_backup(data_dir: Path, db_path: Path, now: Optional[datetime] = None, keep: int = KEEP_DAILY) -> Optional[Path]:
    """One backup per calendar day (gymbuddy-daily-YYYYMMDD.db); keeps the newest `keep` daily files and
    never touches other files (manual backups stay). Returns the new path, or None if today's exists."""
    now = now or datetime.now()
    d = Path(data_dir) / "backups"
    d.mkdir(parents=True, exist_ok=True)
    dest = d / f"gymbuddy-daily-{now.strftime('%Y%m%d')}.db"
    if dest.exists():
        return None
    _online_backup(Path(db_path), dest)
    for old in sorted(f for f in d.iterdir() if DAILY_RE.match(f.name))[:-keep]:
        old.unlink(missing_ok=True)
    return dest


class DailyBackupJob:
    """Background thread inside the server: first check shortly after start, then every `every_s`."""

    def __init__(self, data_dir: Path, db_path: Path, every_s: float = 3600.0, first_delay_s: float = 20.0,
                 now: Callable[[], datetime] = datetime.now, keep: int = KEEP_DAILY):
        self.data_dir, self.db_path, self.every_s, self.first_delay_s = Path(data_dir), Path(db_path), every_s, first_delay_s
        self.now, self.keep = now, keep
        self._stop = threading.Event()
        self._t: Optional[threading.Thread] = None
        self.last_error: Optional[str] = None

    def run_once(self) -> Optional[Path]:
        try:
            p = daily_backup(self.data_dir, self.db_path, self.now(), self.keep)
            self.last_error = None
            if p:
                log.info("daily backup written: %s", p.name)
            return p
        except Exception as e:  # never let the job die; the Console shows the failure
            self.last_error = f"{type(e).__name__}: {e}"
            log.error("daily backup failed: %s", self.last_error)
            return None

    def _loop(self) -> None:
        if self._stop.wait(self.first_delay_s):
            return
        while True:
            self.run_once()
            if self._stop.wait(self.every_s):
                return

    def start(self) -> None:
        if self._t is None:
            self._t = threading.Thread(target=self._loop, name="daily-backup", daemon=True)
            self._t.start()

    def stop(self) -> None:
        self._stop.set()


# ------------------------------------------------------------ start at sign-in
Runner = Callable[..., "subprocess.CompletedProcess"]


def _run(args: List[str]) -> "subprocess.CompletedProcess":
    flags = 0x08000000 if os.name == "nt" else 0  # CREATE_NO_WINDOW
    return subprocess.run(args, capture_output=True, text=True, timeout=30, creationflags=flags)


def autostart_command(venv_dir: Path, script: Path) -> str:
    """What the task runs: windowless pythonw -> `gymbuddy_cli.py start` (the same detached start as the CLI)."""
    pyw = Path(venv_dir) / "Scripts" / "pythonw.exe"
    py = Path(venv_dir) / "Scripts" / "python.exe"
    exe = pyw if pyw.is_file() else py
    return f'"{exe}" "{script}" start'


def autostart_explain(command: str, task: str = DEFAULT_TASK) -> str:
    return (f"Creates a Task Scheduler task named '{task}' for your Windows user only. When you sign in, it runs "
            f"{command} (hidden, no window), which starts the GymBuddy server in the background if it is not "
            "already running. No administrator rights and no password are needed or stored. "
            "Turn it off any time: gymbuddy autostart off.")


def _task_xml(command: str, user: str, delay: str = "PT30S") -> str:
    exe, _, rest = command.partition('" ')
    exe = exe.lstrip('"')
    return f"""<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Starts the GymBuddy server in the background when you sign in.</Description></RegistrationInfo>
  <Triggers><LogonTrigger><Enabled>true</Enabled><UserId>{escape(user)}</UserId><Delay>{delay}</Delay></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>{escape(user)}</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT10M</ExecutionTimeLimit>
    <StartWhenAvailable>true</StartWhenAvailable>
    <Hidden>true</Hidden>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author"><Exec><Command>{escape(exe)}</Command><Arguments>{escape(rest)}</Arguments></Exec></Actions>
</Task>
"""


def _current_user() -> str:
    dom = os.environ.get("USERDOMAIN", "")
    name = getpass.getuser()
    return f"{dom}\\{name}" if dom else name


def autostart(action: str, command: str, task: str = DEFAULT_TASK, runner: Runner = _run,
              user: Optional[str] = None) -> Tuple[bool, str]:
    """action: on | off | status. Returns (ok, message). `runner` is injectable (tests use a fake)."""
    if action == "status":
        r = runner(["schtasks", "/Query", "/TN", task, "/FO", "LIST", "/V"])
        if r.returncode != 0:
            return True, f"Start with Windows: OFF (no task named '{task}')"
        run_line = next((ln.split(":", 1)[1].strip() for ln in (r.stdout or "").splitlines()
                         if ln.lower().startswith("task to run")), "")
        return True, f"Start with Windows: ON (task '{task}'" + (f" runs {run_line}" if run_line else "") + ")"
    if action == "off":
        q = runner(["schtasks", "/Query", "/TN", task])
        if q.returncode != 0:
            return True, "Start with Windows was already OFF."
        r = runner(["schtasks", "/Delete", "/TN", task, "/F"])
        if r.returncode != 0:
            return False, f"Could not remove the task: {(r.stderr or r.stdout or '').strip()}"
        return True, f"Start with Windows: OFF (task '{task}' removed)"
    if action != "on":
        return False, "usage: gymbuddy autostart on | off | status"
    xml_path = Path(tempfile.gettempdir()) / f"gymbuddy-task-{os.getpid()}.xml"
    try:
        xml_path.write_bytes(b"\xff\xfe" + _task_xml(command, user or _current_user()).encode("utf-16-le"))
        r = runner(["schtasks", "/Create", "/TN", task, "/XML", str(xml_path), "/F"])
    finally:
        xml_path.unlink(missing_ok=True)
    if r.returncode != 0:  # fall back to the plain per-user logon trigger
        r = runner(["schtasks", "/Create", "/TN", task, "/SC", "ONLOGON", "/DELAY", "0000:30", "/RL", "LIMITED",
                    "/TR", command, "/F"])
    if r.returncode != 0:
        return False, f"Could not create the task: {(r.stderr or r.stdout or '').strip()}"
    return True, f"Start with Windows: ON (task '{task}' runs {command} at sign-in)"
