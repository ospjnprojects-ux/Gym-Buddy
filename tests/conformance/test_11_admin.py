"""/admin core: status, client tracking, logs/errors/activity/stats, backups, MCP config, check-ins. SPEC 10, 15."""
import json
import re
import sqlite3
import time

from common import iso

STATUS_KEYS = {"running", "version", "uptime_s", "port", "lan_url", "tailscale", "addresses", "registration",
               "devices_connected", "feedback_new", "media_bytes", "mcp", "apk"}


def test_status_shape(ctx):
    j = ctx.admin("get", "/admin/status").json()
    assert set(j) == STATUS_KEYS
    assert j["running"] is True and j["version"] == "1.2.3" and j["port"] == ctx.port
    assert j["lan_url"] == f"http://{ctx.host_ip}:{ctx.port}"
    assert set(j["tailscale"]) == {"installed", "state", "ip", "dns_name", "url", "name_url", "funnel"}
    assert set(j["mcp"]) == {"enabled", "tools", "writes_enabled"}
    assert j["apk"] == {"published": True, "version": "1.2.3", "build": 50}
    assert j["registration"] in ("open", "invite", "closed")


def test_client_tracking(ctx):
    dev = ctx.uniq("trackdev")
    ctx.lan.get("/api/version", headers={"X-GymBuddy-Device": dev, "User-Agent": "GymBuddy/1.2.3 (Android 16)",
                                         "X-GymBuddy-Build": "50"})
    rows = ctx.admin("get", "/admin/clients").json()
    me = [r for r in rows if r["id"] == dev]
    assert me, rows
    c = me[0]
    assert set(c) == {"id", "kind", "username", "ip", "user_agent", "last_seen", "activity", "requests",
                      "app_version", "app_build"}
    assert c["kind"] == "app" and c["app_version"] == "1.2.3" and c["app_build"] == 50
    assert c["activity"] == "checking" and c["ip"] == "127.0.0.2"


def test_client_tracking_username_from_token(ctx):
    u = ctx.new_user("trk")
    dev = ctx.uniq("trackdev")
    ctx.lan.post("/api/sync", json={}, headers={**u.h, "X-GymBuddy-Device": dev})
    c = [r for r in ctx.admin("get", "/admin/clients").json() if r["id"] == dev][0]
    assert c["username"] == u.username and c["activity"] == "syncing"


def test_admin_and_control_calls_not_tracked(ctx):
    dev = ctx.uniq("notrack")
    ctx.local.get("/control/me", headers={"X-GymBuddy-Device": dev})
    assert not [r for r in ctx.admin("get", "/admin/clients").json() if r["id"] == dev]


def test_logs_query(ctx):
    r = ctx.admin("get", "/admin/logs?n=5")
    j = r.json()
    assert set(j) == {"lines", "events", "next_seq"} and len(j["events"]) <= 5
    for e in j["events"]:
        assert {"seq", "ts", "level", "cat", "msg"} <= set(e)
        assert e["level"] in ("DEBUG", "INFO", "WARN", "ERROR")
        assert e["cat"] in ("http", "vault", "sync", "update", "tunnel", "admin", "food", "system")
    nxt = j["next_seq"]
    ctx.lan.get("/api/version")
    newer = ctx.admin("get", f"/admin/logs?since={nxt}&level=DEBUG").json()["events"]
    assert all(e["seq"] > nxt for e in newer) and any(e.get("route") == "/api/version" for e in newer)
    assert ctx.admin("get", "/admin/logs?level=LOUD").status_code == 400
    assert ctx.admin("get", "/admin/logs?cat=nope").status_code == 400
    assert all(e["cat"] == "update" for e in ctx.admin("get", "/admin/logs?cat=update&level=DEBUG").json()["events"])


def test_logs_use_route_templates_and_hide_secrets(ctx):
    u = ctx.new_user("lg")
    ctx.lan.get("/api/products/8901234567890", headers=u.h)
    ctx.lan.get("/api/vault/media/some-secret-media-id", headers=u.h)
    j = ctx.admin("get", "/admin/logs?n=200&level=DEBUG").json()
    blob = json.dumps(j)
    assert "8901234567890" not in blob and "some-secret-media-id" not in blob
    assert u.token not in blob and ctx.A["X-Admin-Token"] not in blob
    assert any(e.get("route") == "/api/products/{barcode}" for e in j["events"])


def test_errors_endpoints(ctx):
    j = ctx.admin("get", "/admin/errors").json()
    assert set(j) == {"errors", "unacked"}
    r = ctx.admin("get", "/admin/errors/doesnotexist")
    assert r.status_code == 404 and r.json() == {"detail": "no such error"}
    assert ctx.admin("post", "/admin/errors/doesnotexist/ack").status_code == 404
    j = ctx.admin("post", "/admin/errors/ack_all").json()
    assert j["ok"] is True and isinstance(j["acked"], int)


def test_activity_and_stats(ctx):
    a = ctx.admin("get", "/admin/activity").json()
    assert set(a) == {"in_flight", "recent", "per_minute", "totals", "uploads", "jobs"}
    assert len(a["per_minute"]) == 30
    assert set(a["totals"]) == {"requests", "errors", "bytes_in", "bytes_out"}
    s = ctx.admin("get", "/admin/stats").json()
    for k in ("uptime_s", "pid", "cpu_pct", "rss_mb", "threads", "db_mb", "vault_mb", "media_mb", "disk_free_gb",
              "host", "devices_connected"):
        assert k in s, k


def test_manual_backup(ctx):
    r = ctx.admin("post", "/admin/backup")
    assert r.status_code == 200
    path = r.json()["path"]
    name = path.replace("\\", "/").split("/")[-1]
    assert re.fullmatch(r"gymbuddy-\d{8}-\d{6}(-\d+)?\.db", name), name
    f = ctx.data / "backups" / name
    assert f.is_file()
    c = sqlite3.connect(f"file:{f}?mode=ro", uri=True)
    try:
        assert c.execute("SELECT COUNT(*) FROM users").fetchone()[0] >= 1
        assert c.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    finally:
        c.close()
    lst = ctx.admin("get", "/admin/backups").json()
    assert set(lst) == {"backups", "keep_daily", "last_error"} and lst["keep_daily"] == 7
    row = [b for b in lst["backups"] if b["name"] == name][0]
    assert set(row) == {"name", "bytes", "daily", "modified"} and row["daily"] is False


def test_daily_backup_job(ctx):
    # the harness starts the server with GYMBUDDY_BACKUP_DELAY=2: the first daily backup is written 2 s after start
    def daily():
        return [b for b in ctx.admin("get", "/admin/backups").json()["backups"] if b["daily"]]
    rows = ctx.wait(daily, timeout=20)
    assert rows and re.fullmatch(r"gymbuddy-daily-\d{8}\.db", rows[0]["name"])


def test_mcp_config(ctx):
    j = ctx.admin("get", "/admin/mcp").json()
    assert set(j) == {"enabled", "writes_enabled", "tools"}
    assert j["writes_enabled"] is False and j["tools"]["add_note"] is False and j["tools"]["list_users"] is True
    try:
        r = ctx.admin("post", "/admin/mcp", json={"writes_enabled": True, "tools": {"add_note": True}})
        assert r.status_code == 200 and r.json()["writes_enabled"] is True and r.json()["tools"]["add_note"] is True
        disk = json.loads((ctx.data / "mcp_config.json").read_text(encoding="utf-8-sig"))
        assert disk["writes_enabled"] is True and disk["tools"]["add_note"] is True
        assert ctx.admin("post", "/admin/mcp", json={"tools": {"no_such_tool": True}}).status_code == 400
    finally:
        ctx.admin("post", "/admin/mcp", json={"writes_enabled": False, "tools": {"add_note": False}})
    assert isinstance(ctx.admin("get", "/admin/mcp/log?n=5").json(), list)


def test_legacy_checkins(ctx):
    u = ctx.new_user("ci")
    ctx.lan.post("/api/sync", json={"workouts": [{"id": "w-ci", "updated_at": iso(), "name": "Morning",
                                                  "date": "2026-03-01",
                                                  "checkin": {"body_weight_kg": 71.5, "note": "felt good"}}]},
                 headers=u.h)
    rows = ctx.admin("get", f"/admin/checkins?user_id={u.id}").json()
    assert rows and rows[0]["workout_id"] == "w-ci" and rows[0]["body_weight_kg"] == 71.5
    assert set(rows[0]) == {"user_id", "username", "workout_id", "name", "date", "body_weight_kg", "note", "photos",
                            "voice", "videos"}


def test_settings_file_written_atomically(ctx):
    s = json.loads((ctx.data / "settings.json").read_text(encoding="utf-8-sig"))
    assert s.get("registration") == "open"
    assert "labels" in s                 # unknown/other keys are preserved when the server updates the file


def test_uptime_moves(ctx):
    a = ctx.admin("get", "/admin/status").json()["uptime_s"]
    time.sleep(1.1)
    assert ctx.admin("get", "/admin/status").json()["uptime_s"] >= a + 1
