#!/usr/bin/env bash
# GymBuddy nightly backup. Installed to /opt/gymbuddy/deploy/backup.sh; run by gymbuddy-backup.timer.
# By hand:  sudo /opt/gymbuddy/deploy/backup.sh
#
# What it does (safe while the server is running):
#   1. database: sqlite3 ".backup" (a consistent copy even while the server writes), then an integrity check
#   2. every other file in the data folder (vault, media, products, settings, version, admin token)
#      with rsync --link-dest, so unchanged big files are hard links to the previous snapshot
#      (14 snapshots of a 1 GB vault cost ~1 GB, not 14 GB). Skipped: the live db files, the server's
#      own backups/ folder, apk/ (re-publishable) and logs/.
#   3. keeps the newest BACKUP_KEEP snapshots, deletes older ones
#   4. optional: copies the whole backup folder off the box (BACKUP_RSYNC_TARGET or BACKUP_RCLONE_REMOTE)
# Settings come from /etc/gymbuddy/gymbuddy.env (see gymbuddy.env.example).
# Restore: docs/DEPLOY_JETSON.md, section "Restore from a backup".
set -euo pipefail
umask 077

ENV_FILE=${GYMBUDDY_ENV_FILE:-/etc/gymbuddy/gymbuddy.env}
if [[ -z "${GYMBUDDY_DATA:-}" && -r "$ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    set -a; . "$ENV_FILE"; set +a
fi

DATA=${GYMBUDDY_DATA:-/var/lib/gymbuddy/data}
DB=${GYMBUDDY_DB:-$DATA/gymbuddy.db}
BACKUP_DIR=${BACKUP_DIR:-/var/backups/gymbuddy}
BACKUP_KEEP=${BACKUP_KEEP:-14}
BACKUP_RSYNC_TARGET=${BACKUP_RSYNC_TARGET:-}
BACKUP_RCLONE_REMOTE=${BACKUP_RCLONE_REMOTE:-}

log() { echo "backup: $*"; }
die() { echo "backup: ERROR: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
command -v sqlite3 >/dev/null || die "sqlite3 is not installed (sudo apt-get install sqlite3)"
command -v rsync >/dev/null || die "rsync is not installed (sudo apt-get install rsync)"
[[ -d "$DATA" ]] || die "data folder $DATA does not exist"
[[ "$BACKUP_KEEP" =~ ^[0-9]+$ && "$BACKUP_KEEP" -ge 1 ]] || die "BACKUP_KEEP must be a number >= 1"

# One backup at a time.
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
exec 9>"$BACKUP_DIR/.lock"
flock -n 9 || die "another backup is still running"

stamp=$(date +%Y%m%d-%H%M%S)
work="$BACKUP_DIR/.partial-$stamp"
final="$BACKUP_DIR/$stamp"
rm -rf "$BACKUP_DIR"/.partial-*
mkdir -p "$work"

# Free space check: need at least the database size plus 200 MB headroom.
db_kb=0
[[ -f "$DB" ]] && db_kb=$(( $(stat -c %s "$DB") / 1024 ))
free_kb=$(df -Pk "$BACKUP_DIR" | awk 'NR==2 {print $4}')
if (( free_kb < db_kb + 204800 )); then
    rm -rf "$work"
    die "not enough free space in $BACKUP_DIR (${free_kb} KB free)"
fi

# 1. database
if [[ -f "$DB" ]]; then
    sqlite3 -cmd ".timeout 30000" "$DB" ".backup '$work/gymbuddy.db'"
    check=$(sqlite3 "$work/gymbuddy.db" "PRAGMA integrity_check;" | head -n 1)
    if [[ "$check" != "ok" ]]; then
        rm -rf "$work"
        die "integrity check of the copied database failed: $check"
    fi
    log "database copied ($(du -h "$work/gymbuddy.db" | cut -f1)), integrity ok"
else
    log "no database at $DB yet (fresh install?), copying the other files only"
fi

# 2. everything else (hard links to the previous snapshot for unchanged files)
link_args=()
if [[ -d "$BACKUP_DIR/latest/files" ]]; then
    link_args=(--link-dest="$BACKUP_DIR/latest/files")
fi
db_name=$(basename "$DB")
rsync -a --delete ${link_args[@]+"${link_args[@]}"} \
    --exclude="/$db_name" --exclude="/$db_name-journal" --exclude="/$db_name-wal" --exclude="/$db_name-shm" \
    --exclude='/backups/' --exclude='/apk/' --exclude='/logs/' --exclude='/server.pid' \
    --exclude='*.part' --exclude='*.tmp' \
    "$DATA"/ "$work/files/"

{
    echo "created=$stamp"
    echo "host=$(hostname)"
    echo "data=$DATA"
    echo "db=$DB"
} > "$work/BACKUP_INFO.txt"

mv "$work" "$final"
ln -sfn "$stamp" "$BACKUP_DIR/latest"
log "snapshot $final ready ($(du -sh "$final" | cut -f1) counting hard-linked files)"

# 3. retention (snapshot folders are named YYYYmmdd-HHMMSS, so a name sort is a date sort)
mapfile -t snaps < <(find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9][0-1][0-9][0-3][0-9]-*' -printf '%f\n' | sort)
excess=$(( ${#snaps[@]} - BACKUP_KEEP ))
if (( excess > 0 )); then
    for old in "${snaps[@]:0:excess}"; do
        rm -rf -- "${BACKUP_DIR:?}/$old"
        log "deleted old snapshot $old"
    done
fi

# 4. optional off-box copy
if [[ -n "$BACKUP_RSYNC_TARGET" ]]; then
    log "copying to $BACKUP_RSYNC_TARGET"
    rsync -aH --delete --exclude='/.lock' "$BACKUP_DIR"/ "$BACKUP_RSYNC_TARGET"/ || die "rsync to target failed (local backup is fine)"
elif [[ -n "$BACKUP_RCLONE_REMOTE" ]]; then
    command -v rclone >/dev/null || die "BACKUP_RCLONE_REMOTE is set but rclone is not installed (local backup is fine)"
    log "copying latest snapshot to $BACKUP_RCLONE_REMOTE"
    # rclone does not understand hard links, so only the newest snapshot is sent (as a full copy).
    rclone sync --copy-links "$BACKUP_DIR/$stamp" "$BACKUP_RCLONE_REMOTE/latest" || die "rclone failed (local backup is fine)"
fi

log "done"
