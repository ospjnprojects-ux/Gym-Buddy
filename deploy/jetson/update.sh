#!/usr/bin/env bash
# GymBuddy update / rollback for the Python server. Installed to /opt/gymbuddy/deploy/update.sh.
#
#   sudo /opt/gymbuddy/deploy/update.sh                 pull UPDATE_REF from UPDATE_REPO_URL, install, restart, verify
#   sudo /opt/gymbuddy/deploy/update.sh --ref v0.18.0   a specific branch, tag or commit
#   sudo /opt/gymbuddy/deploy/update.sh --source DIR    deploy from a local copy of the repo (install.sh uses this)
#   sudo /opt/gymbuddy/deploy/update.sh --rollback      go back to the previous release
#   sudo /opt/gymbuddy/deploy/update.sh --list          show releases
#   add --no-restart to prepare and switch without (re)starting the service
#
# How it stays safe:
#   * every release is a separate folder /opt/gymbuddy/releases/<id> with its OWN venv;
#     /opt/gymbuddy/current is a symlink switched in one step
#   * the new release must import cleanly (against a throw-away data folder) BEFORE it is switched on
#   * the database is copied (sqlite3 .backup) before the switch
#   * after the restart it waits up to 90 s for GET /api/health; if that fails it switches back to the
#     previous release; if THAT also fails it restores the pre-update database copy and tries once more
# It never deletes the data folder. Settings: /etc/gymbuddy/gymbuddy.env.
set -euo pipefail
umask 022

ROOT=/opt/gymbuddy
RELEASES="$ROOT/releases"
CURRENT="$ROOT/current"
SRC_CLONE="$ROOT/src"
UNIT=gymbuddy.service
LOCK=/run/gymbuddy-update.lock
ENV_FILE=${GYMBUDDY_ENV_FILE:-/etc/gymbuddy/gymbuddy.env}
PY_PATH_FILE=/etc/gymbuddy/python-path      # written by install.sh --python
UV="$ROOT/uv/uv"
export UV_PYTHON_INSTALL_DIR="$ROOT/python"
export UV_CACHE_DIR="$ROOT/.uv-cache"

log() { echo "update: $*"; }
die() { echo "update: ERROR: $*" >&2; exit 1; }

usage() { sed -n '2,10p' "$0"; exit "${1:-0}"; }

MODE=update
REF=""
SOURCE=""
RESTART=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) REF=${2:?--ref needs a value}; shift 2 ;;
        --source) SOURCE=${2:?--source needs a folder}; shift 2 ;;
        --rollback) MODE=rollback; shift ;;
        --list) MODE=list; shift ;;
        --no-restart) RESTART=0; shift ;;
        -h|--help) usage 0 ;;
        *) echo "unknown option: $1" >&2; usage 2 ;;
    esac
done

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
[[ -r "$ENV_FILE" ]] || die "$ENV_FILE is missing; run install.sh first"
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
PORT=${GYMBUDDY_PORT:-8000}
DATA=${GYMBUDDY_DATA:-/var/lib/gymbuddy/data}
DB=${GYMBUDDY_DB:-$DATA/gymbuddy.db}
BACKUP_DIR=${BACKUP_DIR:-/var/backups/gymbuddy}
UPDATE_REPO_URL=${UPDATE_REPO_URL:-https://github.com/ospjnprojects-ux/Gym-Buddy.git}
UPDATE_REF=${UPDATE_REF:-main}
RELEASES_KEEP=${RELEASES_KEEP:-3}
[[ -n "$REF" ]] || REF=$UPDATE_REF

mkdir -p "$RELEASES"
exec 9>"$LOCK"
flock -n 9 || die "another update is running"
trap 'rm -f "$LOCK"' EXIT

current_id() {
    if [[ -L "$CURRENT" ]]; then basename "$(readlink -f "$CURRENT")"; fi
}

list_releases() { find "$RELEASES" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort; }

switch_to() {   # atomic symlink swap
    ln -sfn "$RELEASES/$1" "$ROOT/.current.new"
    mv -T "$ROOT/.current.new" "$CURRENT"
    log "current -> $1"
}

wait_healthy() {  # up to 90 s
    local i
    for i in $(seq 1 45); do
        if curl -fsS --max-time 3 -o /dev/null "http://127.0.0.1:${PORT}/api/health"; then
            log "health ok after ~$(( i * 2 )) s"
            return 0
        fi
        sleep 2
    done
    return 1
}

restart_service() {
    systemctl daemon-reload
    systemctl reset-failed "$UNIT" 2>/dev/null || true
    systemctl restart "$UNIT"
}

if [[ "$MODE" == list ]]; then
    cur=$(current_id)
    while read -r r; do
        [[ -n "$r" ]] || continue
        if [[ "$r" == "$cur" ]]; then echo "* $r (current)"; else echo "  $r"; fi
    done < <(list_releases)
    exit 0
fi

if [[ "$MODE" == rollback ]]; then
    cur=$(current_id)
    [[ -n "$cur" ]] || die "no current release"
    prev=$(list_releases | awk -v c="$cur" '$0 < c' | tail -n 1)
    [[ -n "$prev" ]] || die "no release older than $cur to roll back to"
    switch_to "$prev"
    if (( RESTART )); then
        restart_service
        wait_healthy || die "rolled back to $prev but it is not healthy; see: journalctl -u gymbuddy -n 100"
    fi
    log "rolled back from $cur to $prev"
    log "if the newer release changed the database and $prev misbehaves, restore the copy in $BACKUP_DIR/pre-update/"
    exit 0
fi

# ------------------------------------------------------------------ 1. fetch the code
stamp=$(date +%Y%m%d-%H%M%S)
if [[ -n "$SOURCE" ]]; then
    [[ -f "$SOURCE/server/main.py" ]] || die "$SOURCE does not look like the GymBuddy repo (no server/main.py)"
    id="$stamp-local"
else
    command -v git >/dev/null || die "git is not installed"
    if [[ ! -d "$SRC_CLONE/.git" ]]; then
        log "cloning $UPDATE_REPO_URL"
        git clone --quiet "$UPDATE_REPO_URL" "$SRC_CLONE"
    fi
    git -C "$SRC_CLONE" remote set-url origin "$UPDATE_REPO_URL"
    git -C "$SRC_CLONE" fetch --quiet --prune --tags origin
    if sha=$(git -C "$SRC_CLONE" rev-parse --verify --quiet "origin/$REF^{commit}"); then :;
    elif sha=$(git -C "$SRC_CLONE" rev-parse --verify --quiet "$REF^{commit}"); then :;
    else die "cannot find branch/tag/commit '$REF'"; fi
    id="$stamp-$(git -C "$SRC_CLONE" rev-parse --short=10 "$sha")"
    cur=$(current_id)
    if [[ -n "$cur" && "$cur" == *"-${id##*-}" ]]; then
        log "already running ${id##*-} ($cur); nothing to do"
        exit 0
    fi
fi
rel="$RELEASES/$id"
log "preparing release $id"
rm -rf "$rel"
mkdir -p "$rel"
cleanup_failed() { rm -rf "$rel"; }

if [[ -n "$SOURCE" ]]; then
    rsync -a --exclude='/server/data/' --exclude='.venv/' --exclude='__pycache__/' --exclude='*.pyc' \
        "$SOURCE/server" "$rel/"
    rsync -a "$SOURCE/deploy" "$rel/"
    mkdir -p "$rel/docs"
    if [[ -f "$SOURCE/docs/DEPLOY_JETSON.md" ]]; then cp "$SOURCE/docs/DEPLOY_JETSON.md" "$rel/docs/"; fi
else
    git -C "$SRC_CLONE" archive --format=tar "$sha" server deploy docs/DEPLOY_JETSON.md | tar -x -C "$rel"
    echo "$sha" > "$rel/COMMIT"
fi
# Real data never lives in a release folder.
rm -rf "$rel/server/data"

# ------------------------------------------------------------------ 2. Python environment
if [[ -s "$PY_PATH_FILE" ]]; then
    py=$(cat "$PY_PATH_FILE")
    "$py" -m venv "$rel/venv" || { cleanup_failed; die "venv creation failed with $py"; }
    "$rel/venv/bin/python" -m pip install --quiet --upgrade pip || { cleanup_failed; die "pip upgrade failed"; }
    "$rel/venv/bin/python" -m pip install --quiet -r "$rel/server/requirements.txt" \
        || { cleanup_failed; die "pip install failed"; }
else
    [[ -x "$UV" ]] || { cleanup_failed; die "uv not found at $UV; run install.sh first"; }
    "$UV" venv --quiet --python 3.11 "$rel/venv" || { cleanup_failed; die "venv creation failed"; }
    "$UV" pip install --quiet --python "$rel/venv/bin/python" -r "$rel/server/requirements.txt" \
        || { cleanup_failed; die "pip install failed"; }
fi
ver=$("$rel/venv/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])')
[[ "$ver" == "3.11" || "$ver" == "3.12" ]] || log "WARNING: Python $ver (the server is developed on 3.11)"
"$rel/venv/bin/python" -m compileall -q "$rel/server" >/dev/null || true

# ------------------------------------------------------------------ 3. smoke test (throw-away data folder)
smoke=$(mktemp -d)
if ! (cd "$rel/server" && GYMBUDDY_DATA="$smoke" GYMBUDDY_DB="$smoke/gymbuddy.db" GYMBUDDY_PORT=8099 \
        timeout 120 "$rel/venv/bin/python" -c 'import main; assert main.app' ) >"$smoke.log" 2>&1; then
    tail -n 30 "$smoke.log" >&2 || true
    rm -rf "$smoke" "$smoke.log"
    cleanup_failed
    die "the new release does not start (import failed); nothing was changed"
fi
rm -rf "$smoke" "$smoke.log"
chown -R root:root "$rel"
chmod -R go-w "$rel"
log "release $id built and import-tested"

# ------------------------------------------------------------------ 4. database copy before the switch
snap=""
if [[ -f "$DB" ]] && command -v sqlite3 >/dev/null; then
    mkdir -p "$BACKUP_DIR/pre-update"
    chmod 700 "$BACKUP_DIR" "$BACKUP_DIR/pre-update"
    snap="$BACKUP_DIR/pre-update/gymbuddy-before-$id.db"
    sqlite3 -cmd ".timeout 30000" "$DB" ".backup '$snap'"
    chmod 600 "$snap"
    log "database copied to $snap"
    # keep the 5 newest pre-update copies
    find "$BACKUP_DIR/pre-update" -maxdepth 1 -name 'gymbuddy-before-*.db' -printf '%f\n' | sort | head -n -5 \
        | while read -r f; do rm -f "$BACKUP_DIR/pre-update/$f"; done
fi

# ------------------------------------------------------------------ 5. switch + restart + verify
prev=$(current_id)
switch_to "$id"
# the helper scripts follow the release (copied, not linked, so a rollback keeps working scripts)
install -d -m 755 "$ROOT/deploy"
for f in backup.sh healthcheck.sh update.sh gymbuddy-cli.sh; do
    if [[ -f "$rel/deploy/jetson/$f" ]]; then
        install -m 755 "$rel/deploy/jetson/$f" "$ROOT/deploy/$f.new"
        mv -f "$ROOT/deploy/$f.new" "$ROOT/deploy/$f"
    fi
done

if (( RESTART )); then
    restart_service
    if ! wait_healthy; then
        log "new release $id is NOT healthy; recent log:"
        journalctl -u "$UNIT" -n 40 --no-pager >&2 || true
        if [[ -n "$prev" && -d "$RELEASES/$prev" ]]; then
            log "rolling back to $prev"
            switch_to "$prev"
            restart_service
            if wait_healthy; then
                die "update failed and was rolled back to $prev (the server is running the old version)"
            fi
            if [[ -n "$snap" && -f "$snap" ]]; then
                log "old release also unhealthy: restoring the database copied before the update"
                systemctl stop "$UNIT"
                mv -f "$DB" "$DB.failed-$id"
                rm -f "$DB-wal" "$DB-shm"
                install -o gymbuddy -g gymbuddy -m 640 "$snap" "$DB"
                restart_service
                wait_healthy && die "rolled back code AND database to before $id; the failed database is kept as $DB.failed-$id"
            fi
            die "server is down after a failed update; see journalctl -u gymbuddy and docs/DEPLOY_JETSON.md (Troubleshooting)"
        fi
        die "first release $id is not healthy; see journalctl -u gymbuddy -n 100"
    fi
fi

# ------------------------------------------------------------------ 6. prune old releases (never current/previous)
cur=$(current_id)
mapfile -t all < <(list_releases)
excess=$(( ${#all[@]} - RELEASES_KEEP ))
if (( excess > 0 )); then
    for r in "${all[@]:0:excess}"; do
        [[ "$r" == "$cur" || "$r" == "$prev" ]] && continue
        rm -rf -- "${RELEASES:?}/$r"
        log "removed old release $r"
    done
fi
log "done: running $id"
