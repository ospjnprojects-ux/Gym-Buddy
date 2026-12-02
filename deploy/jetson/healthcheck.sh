#!/usr/bin/env bash
# GymBuddy health check / watchdog. Installed to /opt/gymbuddy/deploy/healthcheck.sh and run every
# 2 minutes by gymbuddy-health.timer. By hand: sudo /opt/gymbuddy/deploy/healthcheck.sh
#
# Asks the server GET http://127.0.0.1:<port>/api/health. After HEALTH_FAILS_BEFORE_RESTART failures
# in a row it restarts the gymbuddy service. It never starts a server that an admin stopped on purpose
# (service "inactive"), and it does nothing while update.sh is running.
set -euo pipefail

ENV_FILE=${GYMBUDDY_ENV_FILE:-/etc/gymbuddy/gymbuddy.env}
if [[ -z "${GYMBUDDY_PORT:-}" && -r "$ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    set -a; . "$ENV_FILE"; set +a
fi
PORT=${GYMBUDDY_PORT:-8000}
LIMIT=${HEALTH_FAILS_BEFORE_RESTART:-3}
STATE_DIR=/var/lib/gymbuddy-health
COUNT_FILE="$STATE_DIR/failcount"
UPDATE_LOCK=/run/gymbuddy-update.lock
UNIT=gymbuddy.service

mkdir -p "$STATE_DIR"

# An update is in progress: it does its own health checks and rollback.
if [[ -e "$UPDATE_LOCK" ]]; then
    echo "health: update in progress, skipping"
    exit 0
fi

state=$(systemctl is-active "$UNIT" || true)
case "$state" in
    active|activating|reloading) ;;
    failed)
        # Restart=on-failure gave up (StartLimitBurst). Try once more per check, loudly.
        echo "health: $UNIT is in 'failed' state, trying a restart" >&2
        systemctl reset-failed "$UNIT" || true
        systemctl restart "$UNIT" || true
        exit 0 ;;
    *)
        echo "health: $UNIT is '$state' (stopped on purpose?), not touching it"
        echo 0 > "$COUNT_FILE"
        exit 0 ;;
esac

if curl -fsS --max-time 5 -o /dev/null "http://127.0.0.1:${PORT}/api/health"; then
    prev=$(cat "$COUNT_FILE" 2>/dev/null || echo 0)
    if [[ "$prev" != "0" ]]; then
        echo "health: ok again after $prev failed check(s)"
    fi
    echo 0 > "$COUNT_FILE"
    exit 0
fi

fails=$(( $(cat "$COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$fails" > "$COUNT_FILE"
echo "health: check failed ($fails/$LIMIT)" >&2
if (( fails >= LIMIT )); then
    echo "health: restarting $UNIT after $fails failed checks" >&2
    echo 0 > "$COUNT_FILE"
    systemctl restart "$UNIT"
fi
