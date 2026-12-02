"""Cross-cutting middleware: /admin lockout, header/body limits, early 401, error shapes. SPEC sections 1-3."""
import socket

import httpx

FORBIDDEN = {"detail": "forbidden"}


def test_admin_needs_token(ctx):
    r = ctx.local.get("/admin/status")
    assert r.status_code == 403 and r.json() == FORBIDDEN


def test_admin_wrong_token(ctx):
    r = ctx.local.get("/admin/status", headers={"X-Admin-Token": "fake-wrong-token-value"})
    assert r.status_code == 403 and r.json() == FORBIDDEN


def test_admin_refused_from_lan_even_with_token(ctx):
    r = ctx.lan.get("/admin/status", headers=ctx.A)
    assert r.status_code == 403 and r.json() == FORBIDDEN


def test_admin_refused_when_proxied_even_from_loopback(ctx):
    for h in ({"X-Forwarded-For": "203.0.113.5"}, {"Via": "1.1 proxy"}, {"Forwarded": "for=203.0.113.5"},
              {"X-Real-IP": "203.0.113.5"}, {"CF-Connecting-IP": "203.0.113.5"}, {"True-Client-IP": "203.0.113.5"},
              {"X-Forwarded-Host": "x.example"}, {"X-Forwarded-Proto": "https"}, {"X-Forwarded-Port": "443"},
              {"Tailscale-User-Login": "someone@example.com"}):
        r = ctx.local.get("/admin/status", headers={**ctx.A, **h})
        assert r.status_code == 403 and r.json() == FORBIDDEN, h


def test_admin_lockout_any_spelling_and_unknown_paths(ctx):
    for p in ("/ADMIN/status", "/Admin/users", "/administrator", "/admin", "/admin/no-such-route"):
        r = ctx.local.get(p)
        assert r.status_code == 403 and r.json() == FORBIDDEN, p
    r = ctx.local.delete("/admin/status")          # wrong method, no token: still the lockout answer
    assert r.status_code == 403 and r.json() == FORBIDDEN
    # a doubled slash (HTTP clients normalise it, so send it raw)
    out = _raw(ctx, b"GET //admin/status HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n")
    assert out.startswith(b"HTTP/1.1 403") and b'"forbidden"' in out


def test_admin_unknown_route_with_token_is_404(ctx):
    r = ctx.admin("get", "/admin/no-such-route")
    assert r.status_code == 404


def test_too_many_headers_431(ctx):
    h = {f"X-Pad-{i}": "x" for i in range(105)}
    r = ctx.lan.get("/api/health", headers=h)
    assert r.status_code == 431
    assert r.json() == {"error": "headers_too_large", "message": "request headers too large"}


def test_header_value_too_long_431(ctx):
    r = ctx.lan.get("/api/health", headers={"X-Long": "a" * 9000})
    assert r.status_code == 431 and r.json()["error"] == "headers_too_large"


def _raw(ctx, data: bytes) -> bytes:
    s = socket.create_connection(("127.0.0.1", ctx.port), timeout=10)
    try:
        s.sendall(data)
        out = b""
        s.settimeout(5)
        try:
            while True:                     # every raw request says "Connection: close": read until EOF
                chunk = s.recv(65536)
                if not chunk:
                    break
                out += chunk
        except socket.timeout:
            pass
        return out
    finally:
        s.close()


def test_bad_content_length_400(ctx):
    out = _raw(ctx, b"POST /api/auth/login HTTP/1.1\r\nHost: t\r\nContent-Length: -5\r\nConnection: close\r\n\r\n")
    assert out.startswith(b"HTTP/1.1 400"), out[:80]


def test_body_cap_declared_length_413(ctx):
    r = ctx.lan.post("/control/pair", content=b"x" * 70000, headers={"Content-Type": "application/json"})
    assert r.status_code == 413
    j = r.json()
    assert j["error"] == "too_large" and j["limit"] == 64 * 1024


def test_body_cap_streamed_without_length_413(ctx):
    def gen():
        for _ in range(40):
            yield b"y" * 4096
    r = ctx.local.post("/control/pair", content=gen(), headers={"Content-Type": "application/json"})
    assert r.status_code == 413 and r.json()["error"] == "too_large"


def test_default_body_cap_2mib(ctx):
    r = ctx.local.post("/api/auth/login", content=b"{" + b" " * (2 * 1024 * 1024 + 10) + b"}",
                       headers={"Content-Type": "application/json"})
    assert r.status_code == 413 and r.json()["limit"] == 2 * 1024 * 1024


def test_early_401_for_unauthenticated_write(ctx):
    r = ctx.lan.post("/api/sync", json={"notes": []})
    assert r.status_code == 401
    assert r.json() == {"detail": "missing or invalid token"}
    assert r.headers.get("www-authenticate") == "Bearer"


def test_401_on_get_with_bad_token(ctx):
    r = ctx.lan.get("/api/workouts", headers={"Authorization": "Bearer fake-not-a-token"})
    assert r.status_code == 401 and r.json() == {"detail": "missing or invalid token"}


def test_422_never_echoes_values(ctx):
    marker = "fake-secret-marker-xyz"
    r = ctx.lan.post("/api/auth/login", json={"username": ["a"], "password": {"x": marker}})
    assert r.status_code == 422
    j = r.json()
    assert isinstance(j["detail"], list) and j["detail"]
    for e in j["detail"]:
        assert set(e) == {"loc", "msg", "type"}
    assert marker not in r.text


def test_422_on_invalid_json(ctx):
    r = ctx.lan.post("/api/auth/login", content=b"{not json", headers={"Content-Type": "application/json"})
    assert r.status_code == 422


def test_security_headers_everywhere(ctx):
    for r in (ctx.lan.get("/api/version"), ctx.lan.get("/api/nope"), ctx.admin("get", "/admin/status")):
        assert r.headers.get("x-content-type-options") == "nosniff"
        assert r.headers.get("referrer-policy") == "no-referrer"


def test_control_responses_no_store(ctx):
    r = ctx.local.get("/control/me")
    assert r.headers.get("cache-control") == "no-store"


def test_http_1_1_keepalive_works(ctx):
    with httpx.Client(base_url=ctx.base) as c:
        assert all(c.get("/api/health").status_code == 200 for _ in range(3))
