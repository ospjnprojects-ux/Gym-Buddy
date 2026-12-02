#!/usr/bin/env bash
# GymBuddy server installer for a headless Linux box (written for the NVIDIA Jetson Nano, aarch64,
# Ubuntu 18.04 / JetPack 4.x; also fine on Ubuntu 20.04/22.04 and Raspberry Pi OS 64-bit).
# Safe to run again: every step checks what is already there. It never touches existing data.
#
# Run from a copy of the repo ON the Jetson:
#   git clone https://github.com/ospjnprojects-ux/Gym-Buddy.git ~/Gym-Buddy
#   cd ~/Gym-Buddy && sudo bash deploy/jetson/install.sh
#
# Options:
#   --python /path/to/python3.11   use this Python instead of downloading one with uv
#   --runtime docker               install the Docker variant instead of the native venv
#   --no-start                     install everything but do not start the server
#   --no-apt                       do not install system packages (you did it yourself)
#
# What it sets up (details in docs/DEPLOY_JETSON.md):
#   user/group  gymbuddy (system account, no login, no password)
#   /opt/gymbuddy                 code: releases/<id>, current -> active release, deploy/ helper scripts
#   /var/lib/gymbuddy/data        ALL real data (put /var/lib/gymbuddy on the SSD first)
#   /var/backups/gymbuddy         nightly backups (root only)
#   /etc/gymbuddy/gymbuddy.env    settings (from deploy/jetson/gymbuddy.env.example)
#   systemd: gymbuddy.service, gymbuddy-backup.timer (03:30), gymbuddy-health.timer (every 2 min)
#   journald size cap, /usr/local/bin/gymbuddy (CLI)
set -euo pipefail
umask 022

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$SCRIPT_DIR/../.." && pwd)
ROOT=/opt/gymbuddy
VAR=/var/lib/gymbuddy
ETC=/etc/gymbuddy
BACKUPS=/var/backups/gymbuddy

PYTHON=""
RUNTIME=venv
START=1
APT=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --python) PYTHON=${2:?--python needs a path}; shift 2 ;;
        --runtime) RUNTIME=${2:?--runtime needs venv or docker}; shift 2 ;;
        --no-start) START=0; shift ;;
        --no-apt) APT=0; shift ;;
        -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
        *) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
    esac
done

say() { echo; echo "==> $*"; }
die() { echo "install: ERROR: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run with sudo:  sudo bash deploy/jetson/install.sh"
[[ -f "$REPO/server/main.py" ]] || die "run this from inside the GymBuddy repo (server/main.py not found under $REPO)"
[[ "$RUNTIME" == venv || "$RUNTIME" == docker ]] || die "--runtime must be venv or docker"
command -v systemctl >/dev/null || die "systemd is required"
arch=$(uname -m)
[[ "$arch" == aarch64 ]] || echo "note: this machine is $arch, not aarch64; continuing anyway"

# ------------------------------------------------------------------ 1. system packages
if (( APT )); then
    say "System packages"
    pkgs=(ca-certificates curl git rsync sqlite3 util-linux tar)
    missing=()
    for p in "${pkgs[@]}"; do
        dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p")
    done
    if (( ${#missing[@]} )); then
        apt-get update -q
        DEBIAN_FRONTEND=noninteractive apt-get install -y -q "${missing[@]}"
    else
        echo "all present"
    fi
fi

# ------------------------------------------------------------------ 2. user and folders
say "User and folders"
if ! id gymbuddy >/dev/null 2>&1; then
    useradd --system --user-group --home-dir "$VAR" --no-create-home --shell /usr/sbin/nologin gymbuddy
    echo "created system user gymbuddy"
else
    echo "user gymbuddy exists"
fi
if [[ -d "$VAR" ]] && ! mountpoint -q "$VAR" && ! mountpoint -q /var/lib; then
    root_dev=$(df -P / | awk 'NR==2 {print $1}')
    var_dev=$(df -P "$VAR" | awk 'NR==2 {print $1}')
    if [[ "$root_dev" == "$var_dev" && "$root_dev" == /dev/mmcblk* ]]; then
        echo "WARNING: $VAR is on the microSD card. SD cards wear out under database writes;"
        echo "         mount an SSD there first (docs/DEPLOY_JETSON.md, step 4). Continuing."
    fi
fi
install -d -m 755 -o root -g root "$ROOT" "$ROOT/releases" "$ROOT/bin" "$ROOT/deploy"
install -d -m 750 -o gymbuddy -g gymbuddy "$VAR" "$VAR/data"
install -d -m 750 -o root -g gymbuddy "$ETC"
install -d -m 700 -o root -g root "$BACKUPS"

# ------------------------------------------------------------------ 3. settings file (never overwritten)
say "Settings"
if [[ ! -f "$ETC/gymbuddy.env" ]]; then
    install -m 640 -o root -g gymbuddy "$SCRIPT_DIR/gymbuddy.env.example" "$ETC/gymbuddy.env"
    echo "created $ETC/gymbuddy.env from the template (edit it if needed)"
else
    echo "$ETC/gymbuddy.env exists, left as is"
fi
if [[ -n "$PYTHON" ]]; then
    [[ -x "$PYTHON" ]] || die "--python $PYTHON is not an executable"
    "$PYTHON" -c 'import sys, venv; assert sys.version_info >= (3, 11)' || die "$PYTHON is not Python 3.11+ with venv"
    echo "$PYTHON" > "$ETC/python-path"
    echo "using Python $PYTHON"
fi

# ------------------------------------------------------------------ 4. helper scripts + CLI
say "Helper scripts"
for f in backup.sh healthcheck.sh update.sh gymbuddy-cli.sh; do
    install -m 755 -o root -g root "$SCRIPT_DIR/$f" "$ROOT/deploy/$f"
done
ln -sfn "$ROOT/deploy/gymbuddy-cli.sh" /usr/local/bin/gymbuddy
echo "installed to $ROOT/deploy; command: sudo gymbuddy <logs|errors|stats|backup|...>"

# ------------------------------------------------------------------ 5. journald size cap
say "Journal size cap"
install -d -m 755 /etc/systemd/journald.conf.d
install -m 644 "$SCRIPT_DIR/systemd/journald-gymbuddy.conf" /etc/systemd/journald.conf.d/gymbuddy.conf
install -d -m 2755 -g systemd-journal /var/log/journal 2>/dev/null || install -d -m 2755 /var/log/journal
systemctl restart systemd-journald || true

# ------------------------------------------------------------------ 6. runtime
if [[ "$RUNTIME" == venv ]]; then
    if [[ ! -s "$ETC/python-path" ]]; then
        say "Python 3.11 via uv (into $ROOT/python)"
        if [[ ! -x "$ROOT/uv/uv" ]]; then
            # Official installer from Astral (uv's makers). UV_VERSION=x.y.z pins a version.
            url="https://astral.sh/uv/install.sh"
            [[ -n "${UV_VERSION:-}" ]] && url="https://astral.sh/uv/${UV_VERSION}/install.sh"
            tmp=$(mktemp)
            curl -LsSf "$url" -o "$tmp"
            env UV_UNMANAGED_INSTALL="$ROOT/uv" sh "$tmp"
            rm -f "$tmp"
        fi
        [[ -x "$ROOT/uv/uv" ]] || die "uv did not install to $ROOT/uv/uv"
        UV_PYTHON_INSTALL_DIR="$ROOT/python" UV_CACHE_DIR="$ROOT/.uv-cache" "$ROOT/uv/uv" python install 3.11
        chmod -R a+rX "$ROOT/python"
    fi

    say "First release (build venv, import test, switch)"
    if [[ -L "$ROOT/current" ]]; then
        echo "a release is already installed ($(basename "$(readlink -f "$ROOT/current")")); deploying this copy as a new one"
    fi
    "$ROOT/deploy/update.sh" --source "$REPO" --no-restart

    say "systemd units"
    install -m 644 "$SCRIPT_DIR/systemd/gymbuddy.service" /etc/systemd/system/gymbuddy.service
else
    say "Docker image (this takes a while on a Nano)"
    command -v docker >/dev/null || die "docker is not installed (JetPack ships it; else: sudo apt-get install docker.io)"
    if docker image inspect gymbuddy-server:local >/dev/null 2>&1; then
        docker tag gymbuddy-server:local gymbuddy-server:previous
    fi
    docker build -t gymbuddy-server:local -f "$REPO/deploy/jetson/docker/Dockerfile" "$REPO"
    uid=$(id -u gymbuddy); gid=$(id -g gymbuddy)
    sed "s/--user 999:999/--user ${uid}:${gid}/" "$SCRIPT_DIR/docker/gymbuddy-docker.service.example" \
        > /etc/systemd/system/gymbuddy.service
    chmod 644 /etc/systemd/system/gymbuddy.service
fi
for u in gymbuddy-backup.service gymbuddy-backup.timer gymbuddy-health.service gymbuddy-health.timer; do
    install -m 644 "$SCRIPT_DIR/systemd/$u" "/etc/systemd/system/$u"
done
systemctl daemon-reload
systemctl enable gymbuddy.service gymbuddy-backup.timer gymbuddy-health.timer >/dev/null
systemctl start gymbuddy-backup.timer gymbuddy-health.timer

# ------------------------------------------------------------------ 7. start + verify
if (( START )); then
    say "Starting the server"
    systemctl restart gymbuddy.service
    # shellcheck disable=SC1091
    port=$( set -a; . "$ETC/gymbuddy.env"; echo "${GYMBUDDY_PORT:-8000}" )
    ok=0
    for _ in $(seq 1 45); do
        if curl -fsS --max-time 3 -o /dev/null "http://127.0.0.1:${port}/api/health"; then ok=1; break; fi
        sleep 2
    done
    if (( ok )); then
        echo "server is up: http://127.0.0.1:${port}/api/health answers"
        echo "from a phone/PC on the same Wi-Fi try one of:"
        for ip in $(hostname -I); do
            [[ "$ip" == *:* ]] && continue
            echo "   http://${ip}:${port}"
        done
    else
        echo "the server did not answer within 90 s; look at:  journalctl -u gymbuddy -n 100 --no-pager" >&2
        exit 1
    fi
else
    echo "not started (--no-start). Start with: sudo systemctl start gymbuddy"
fi

say "Done"
echo "status:   systemctl status gymbuddy"
echo "logs:     journalctl -u gymbuddy -f"
echo "backup:   sudo systemctl start gymbuddy-backup   (nightly at 03:30 anyway)"
echo "update:   sudo $ROOT/deploy/update.sh"
echo "next:     Tailscale (docs/DEPLOY_JETSON.md, step 7)"
