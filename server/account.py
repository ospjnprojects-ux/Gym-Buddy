"""Account deletion (Google Play rule: an app that creates accounts must let people delete them in the app).

One function, delete_account(uid), used by three doors that all end in the same place:
  * the phone:          POST /api/me/delete-account  {password, confirm:"DELETE"}   (main.py; re-authenticates)
  * the owner's tools:  POST /admin/users/{uid}/delete {confirm:"DELETE"}           (admin.py; GUI, CLI)
  * a paired panel:     POST /control/users/{uid}/delete {confirm:"DELETE"}         (control.py; level FULL)

What is USER DATA (deleted) and what is SHARED DATA (kept), decided once here (SPEC.md section 6b):
  deleted  the users row (username, password hash, contribution counters), every token and device row, all sync
           tables (notes, workouts, routines, gyms, day_marks, machines, exercise_defs, feedback, food), every media
           row + the whole media/<uid>/ folder (feedback voice notes included), the vault (items, media rows,
           vault_meta, the PIN recovery package) + the whole vault/<uid>/ folder, food_review answers, problem
           reports sent by this account's devices (diag_reports by device id; empty report groups go too), and
           the username in invites.used_by (set to NULL). The same rows are removed from the database BACKUPS in
           <data>/backups and from the one-time migration copies (<db>.bak-vNN) that have the tables.
  kept     the shared product database (products + photos + label.json/cutout/clean): it never records who sent
           what, so nothing in it can be traced back to the account; label_corrections (stored without user or
           device, by design); ingredients/dishes_ref (owner reference data); operators and control devices (a
           different kind of login, never a phone account); logs (they never contain user ids, usernames or bodies).

Grace period: none. The deletion is immediate and final (the phone asks for the password and a typed DELETE
first). Database rows go in ONE transaction with SQLite secure_delete on (freed pages are zeroed). Files are
removed after the commit; a folder that cannot be removed right now (Windows: a file still open) is written to
<data>/pending_deletes.json and retried after every later deletion and at every server start.

Never logged: user ids, usernames, counts per table are fine (numbers only)."""
import json
import os
import re
import shutil
import threading
from pathlib import Path
from typing import Callable, Optional

import db as _DB
import logbook
import mcp_tools as T

CONFIRM_WORD = "DELETE"
USER_RATE = (5, 900)        # password attempts per account per 15 minutes (also for local callers)
IP_RATE = (20, 3600)        # calls per client IP per hour (local-direct exempt), main.RATE["account_delete"]
PENDING_PATH = T.DATA / "pending_deletes.json"
MEDIA_DIR = T.DATA / "media"
VAULT_DIR = T.DATA / "vault"
BACKUP_DIR = T.DATA / "backups"
SYNC_TABLES = ("notes", "workouts", "routines", "gyms", "day_marks", "machines", "exercise_defs", "feedback", "food")
_UID_RE = re.compile(r"^[0-9a-f]{32}$")
_pending_lock = threading.Lock()


def valid_uid(x) -> bool:
    return isinstance(x, str) and bool(_UID_RE.match(x))


# ------------------------------------------------------------------------------------------ database rows
def _has(c, table: str, col: str = "") -> bool:
    if not _DB.table_exists(c, table):
        return False
    return not col or col in _DB.columns(c, table)


def scrub_rows(c, uid: str) -> dict:
    """Delete every row that belongs to `uid` in an open transaction on `c`. Works on the live database and on
    older backup files (a table or column that does not exist there is skipped). -> {name: rows deleted}."""
    out = {}

    def run(name: str, sql: str, args=()):
        out[name] = out.get(name, 0) + c.execute(sql, args).rowcount

    for t in SYNC_TABLES:
        if _has(c, t, "user_id"):
            run(t, f"DELETE FROM {t} WHERE user_id=?", (uid,))
    if _has(c, "media", "user_id"):
        run("media", "DELETE FROM media WHERE user_id=?", (uid,))
    for t, name in (("vault_items", "vault_items"), ("vault_media", "vault_media"),
                    ("vault_recovery", "vault_recovery"), ("vault_meta", "vault_meta")):
        if _has(c, t, "user_id"):
            run(name, f"DELETE FROM {t} WHERE user_id=?", (uid,))
    if _has(c, "food_review", "user_id"):
        run("food_review", "DELETE FROM food_review WHERE user_id=?", (uid,))
    # problem reports carry the DEVICE id (or "user:<uid>" for a token from before devices existed), never the user
    dev = [r[0] for r in c.execute("SELECT id FROM devices WHERE user_id=?", (uid,))] if _has(c, "devices", "user_id") else []
    if _has(c, "diag_reports", "device_id"):
        keys = dev + ["user:" + uid]
        n = 0
        for i in range(0, len(keys), 500):
            part = keys[i:i + 500]
            n += c.execute("DELETE FROM diag_reports WHERE device_id IN (%s)" % ",".join("?" * len(part)), part).rowcount
        out["problem_reports"] = n
        if _has(c, "diag_groups", "fingerprint"):
            c.execute("DELETE FROM diag_groups WHERE fingerprint NOT IN (SELECT DISTINCT fingerprint FROM diag_reports)")
    if _has(c, "devices", "user_id"):
        run("devices", "DELETE FROM devices WHERE user_id=?", (uid,))
    if _has(c, "auth_tokens", "user_id"):
        run("sessions", "DELETE FROM auth_tokens WHERE user_id=?", (uid,))
    if _has(c, "users", "id"):
        u = c.execute("SELECT username FROM users WHERE id=?", (uid,)).fetchone()
        if u is not None and _has(c, "invites", "used_by"):
            c.execute("UPDATE invites SET used_by=NULL WHERE used_by=?", (u[0],))  # the invite stays 'used'
        run("account", "DELETE FROM users WHERE id=?", (uid,))
    return out


# ------------------------------------------------------------------------------------------------ files
def _count_files(d: Path) -> int:
    try:
        return sum(1 for p in d.rglob("*") if p.is_file())
    except OSError:
        return 0


def _remove_dir(d: Path) -> bool:
    """True when the folder is gone afterwards (or never existed)."""
    if not d.exists():
        return True
    shutil.rmtree(d, ignore_errors=True)
    return not d.exists()


def remove_user_files(uid: str) -> dict:
    """Delete media/<uid>/ and vault/<uid>/. Folders that cannot be removed now go to the pending list."""
    if not valid_uid(uid):
        raise ValueError("bad user id")
    res = {"media": 0, "vault": 0}
    left = False
    for key, base in (("media", MEDIA_DIR), ("vault", VAULT_DIR)):
        d = base / uid
        before = _count_files(d)
        if not _remove_dir(d):
            left = True
        res[key] = before - _count_files(d)
    if left:
        _pending_add(uid)
    return res


def _pending_read() -> list:
    try:
        d = json.loads(PENDING_PATH.read_text(encoding="utf-8-sig"))
        return [u for u in d.get("users", []) if valid_uid(u)] if isinstance(d, dict) else []
    except (OSError, ValueError):
        return []


def _pending_write(users: list) -> None:
    if not users:
        try:
            PENDING_PATH.unlink()
        except OSError:
            pass
        return
    tmp = PENDING_PATH.with_name(PENDING_PATH.name + ".tmp")
    tmp.write_text(json.dumps({"users": sorted(set(users))}, indent=1), encoding="utf-8")
    os.replace(tmp, PENDING_PATH)


def _pending_add(uid: str) -> None:
    with _pending_lock:
        cur = _pending_read()
        if uid not in cur:
            _pending_write(cur + [uid])


def retry_pending() -> int:
    """Remove folders of deleted accounts that could not be removed earlier. -> folders still left."""
    with _pending_lock:
        left = []
        for uid in _pending_read():
            if not all(_remove_dir(base / uid) for base in (MEDIA_DIR, VAULT_DIR)):
                left.append(uid)
        try:
            _pending_write(left)
        except OSError:
            pass
        return len(left)


# ---------------------------------------------------------------------------------------------- backups
def backup_files(db_path: Path) -> list:
    """Every SQLite copy of the database the server keeps: <data>/backups/gymbuddy-*.db and <db>.bak-vNN."""
    files = sorted(BACKUP_DIR.glob("gymbuddy-*.db")) if BACKUP_DIR.is_dir() else []
    files += sorted(db_path.parent.glob(db_path.name + ".bak-v*"))
    return [f for f in files if f.is_file()]


def scrub_backups(uid: str, db_path: Path) -> dict:
    """Remove the account's rows from every backup copy (one transaction per file, secure_delete on).
    A file that fails is counted and left as it was (SQLite rolls the transaction back)."""
    res = {"checked": 0, "cleaned": 0, "failed": 0}
    for f in backup_files(db_path):
        res["checked"] += 1
        try:
            c = _DB.connect(f, autocommit=True, row=False)
            try:
                c.execute("PRAGMA secure_delete=ON")
                with _DB.transaction(c, immediate=True):
                    n = sum(scrub_rows(c, uid).values())
                if n:
                    res["cleaned"] += 1
            finally:
                c.close()
        except Exception:  # a corrupt or locked copy must not stop the deletion of the account itself
            res["failed"] += 1
    return res


# ------------------------------------------------------------------------------------------------- main
def delete_account(uid: str, *, by: str = "account holder") -> Optional[dict]:
    """Delete the account `uid` and everything tied to it. None when no such account exists.
    -> {"ok":true, "deleted":{name:n}, "files":{"media":n,"vault":n}, "backups":{"checked","cleaned","failed"}}"""
    import main as m  # circular on purpose (like admin.py): only attributes, at call time
    if not valid_uid(uid):
        return None
    with m._lock:
        c = _DB.connect(m.DB_PATH, autocommit=True)
        try:
            c.execute("PRAGMA secure_delete=ON")  # freed pages are zeroed, the text does not linger in the file
            with _DB.transaction(c, immediate=True):
                u = c.execute("SELECT username FROM users WHERE id=?", (uid,)).fetchone()
                if u is None:
                    return None
                username = u[0]
                deleted = scrub_rows(c, uid)
                empty = c.execute("SELECT COUNT(*) FROM users").fetchone()[0] == 0
        finally:
            c.close()
    if empty:
        # the 'very first account is always allowed' rule must not re-open registration on a server that
        # had accounts and lost the last one (SPEC section 4): from now on the registration mode decides
        m.update_settings({"accounts_existed": True})
    files = remove_user_files(uid)
    backups = scrub_backups(uid, Path(m.DB_PATH))
    retry_pending()
    try:
        import admin
        admin.forget_user(username)  # in-memory 'last seen' and the client list drop the name
    except Exception:
        pass
    rows = sum(deleted.values())
    logbook.emit("INFO", "admin", f"account deleted by the {by}: {rows} rows, "
                                  f"{files['media'] + files['vault']} files, {backups['cleaned']} backups cleaned"
                                  + (f", {backups['failed']} backups could not be cleaned" if backups["failed"] else ""))
    return {"ok": True, "deleted": deleted, "files": files, "backups": backups}


def install(app) -> None:
    """Startup hook: finish folder removals that failed earlier."""
    app.on_event("startup")(retry_pending)
