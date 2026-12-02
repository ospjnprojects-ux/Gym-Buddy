"""Cloudflare quick-tunnel manager, driven with a FAKE cloudflared (never a real tunnel). SPEC 5, 10, 15.
The harness sets GYMBUDDY_CLOUDFLARED to fixtures/fake_cloudflared.py, which prints a fake trycloudflare address.
An implementation under test must start that program (a `.py` path is run with a Python interpreter) or the
runner must point GYMBUDDY_TEST_FAKE_CLOUDFLARED at an equivalent native fake."""
from test_12_control import bearer, token

FAKE_URL = "https://fake-words-here.trycloudflare.com"


def _wait_state(ctx, path, state, headers=None):
    def ok():
        r = ctx.local.get(path, headers=headers) if headers else ctx.admin("get", path)
        j = r.json()
        return j if j["state"] == state else None
    return ctx.wait(ok, timeout=20, step=0.3)


def test_tunnel_start_status_stop(ctx):
    j = ctx.admin("get", "/admin/tunnel").json()
    assert set(j) == {"installed", "state", "url", "started_at", "error"} and j["installed"] is True
    r = ctx.admin("post", "/admin/tunnel/start")
    assert r.status_code == 200 and r.json()["state"] in ("starting", "running")
    try:
        j = _wait_state(ctx, "/admin/tunnel", "running")
        assert j and j["url"] == FAKE_URL and j["started_at"]
        kinds = {a["kind"]: a["url"] for a in ctx.lan.get("/api/addresses").json()["addresses"]}
        assert kinds.get("tunnel") == FAKE_URL
        st = ctx.admin("get", "/admin/status").json()
        assert any(a["kind"] == "tunnel" for a in st["addresses"])
        # the tunnel address is never written to the logbook (it is redacted to *.trycloudflare.com)
        assert "fake-words-here" not in ctx.events_text()
        assert ctx.admin("post", "/admin/tunnel/start").json()["state"] == "running"         # idempotent
    finally:
        r = ctx.admin("post", "/admin/tunnel/stop")
    assert r.status_code == 200 and r.json()["state"] == "stopped" and r.json()["url"] is None
    kinds = {a["kind"] for a in ctx.lan.get("/api/addresses").json()["addresses"]}
    assert "tunnel" not in kinds


def test_control_tunnel_start_stop(ctx):
    c = bearer(token(ctx, "control"))
    r = ctx.local.post("/control/tunnel/start", headers=c)
    assert r.status_code == 200 and r.json()["state"] in ("starting", "running")
    try:
        assert _wait_state(ctx, "/control/tunnel", "running", headers=c)
    finally:
        r = ctx.local.post("/control/tunnel/stop", headers=c)
    assert r.json()["state"] == "stopped"
