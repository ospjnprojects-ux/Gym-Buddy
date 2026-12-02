"""Every operation listed in docs/api/openapi.json exists on the server under test (no router-level 404/405), and
the server offers no extra undocumented doors in the probed set. Calls use harmless placeholder ids; the few
operations with real side effects (shutdown, tunnel start) are skipped here (covered elsewhere or deliberately not)."""
import json
from pathlib import Path

from test_12_control import bearer, token

SPEC = Path(__file__).resolve().parents[2] / "docs" / "api" / "openapi.json"
SKIP = {("post", "/admin/shutdown"), ("post", "/control/shutdown"), ("post", "/admin/tunnel/start"),
        ("post", "/control/tunnel/start")}
ROUTER_404 = {"detail": "Not Found"}


def _ops():
    spec = json.loads(SPEC.read_text(encoding="utf-8"))
    for path, ops in spec["paths"].items():
        for method in ops:
            if method in ("get", "post", "put", "delete", "head"):
                yield method, path


def test_openapi_lists_172_operations(ctx):
    ops = list(_ops())
    assert len(ops) == 172, len(ops)


def test_every_documented_route_exists(ctx):
    u = ctx.new_user("routes")
    full = bearer(token(ctx, "full"))
    missing = []
    for method, path in _ops():
        if (method, path) in SKIP:
            continue
        url = path
        for name in ("barcode", "role", "which", "mid", "user_id", "uid", "fid", "eid", "rid", "iid", "did",
                     "name", "ref"):
            url = url.replace("{" + name + "}", {"barcode": "00000000", "role": "nutrition", "which": "clean",
                                                 "mid": "0000000000000000"}.get(name, "zz0000"))
        if path.startswith("/admin"):
            h = dict(ctx.A)
        elif path.startswith("/control"):
            h = full
        else:
            h = u.h
        r = ctx.local.request(method.upper(), url, headers=h)
        if r.status_code == 405:
            missing.append((method, path, 405))
        elif r.status_code == 404:
            try:
                body = r.json()
            except ValueError:
                body = None
            if body == ROUTER_404:
                missing.append((method, path, 404))
    assert missing == [], missing


def test_undocumented_paths_are_404(ctx):
    for p in ("/api/admin", "/api/debug", "/control/admin", "/api/v2/sync", "/metrics", "/.env", "/server/data"):
        r = ctx.local.get(p, headers=ctx.owner.h)
        assert r.status_code == 404, p
