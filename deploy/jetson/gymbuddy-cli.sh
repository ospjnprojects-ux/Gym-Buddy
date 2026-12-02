#!/usr/bin/env bash
# `gymbuddy` command on the Jetson (install.sh links /usr/local/bin/gymbuddy to this file).
# Runs the normal GymBuddy CLI (server/gymbuddy_cli.py) as the gymbuddy user with the right
# data folder, e.g.:  sudo gymbuddy logs -n 50     sudo gymbuddy errors     sudo gymbuddy backup --list
# Starting and stopping is systemd's job on this box, not the CLI's.
set -euo pipefail

case "${1:-}" in
    start|stop|restart)
        echo "On the Jetson the server is run by systemd. Use:  sudo systemctl $1 gymbuddy"
        echo "Status: systemctl status gymbuddy    Logs: journalctl -u gymbuddy -f"
        exit 2 ;;
    autostart)
        echo "Autostart is systemd's job here (sudo systemctl enable|disable gymbuddy)."
        exit 2 ;;
    tunnel)
        echo "The Cloudflare quick tunnel is Windows-only in this setup. On the Jetson use Tailscale"
        echo "(tailscale serve), see docs/DEPLOY_JETSON.md."
        exit 2 ;;
esac

if [[ $EUID -ne 0 ]]; then
    exec sudo "$0" "$@"
fi

ENV_FILE=${GYMBUDDY_ENV_FILE:-/etc/gymbuddy/gymbuddy.env}
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a

PY=/opt/gymbuddy/current/venv/bin/python
CLI=/opt/gymbuddy/current/server/gymbuddy_cli.py
[[ -x "$PY" && -f "$CLI" ]] || { echo "GymBuddy is not installed under /opt/gymbuddy/current" >&2; exit 1; }

cd /var/lib/gymbuddy
exec runuser -u gymbuddy -- env \
    GYMBUDDY_PORT="${GYMBUDDY_PORT:-8000}" \
    GYMBUDDY_DATA="${GYMBUDDY_DATA:-/var/lib/gymbuddy/data}" \
    GYMBUDDY_DB="${GYMBUDDY_DB:-/var/lib/gymbuddy/data/gymbuddy.db}" \
    PYTHONDONTWRITEBYTECODE=1 \
    "$PY" "$CLI" "$@"
