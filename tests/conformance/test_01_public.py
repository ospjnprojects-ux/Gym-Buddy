"""Public group: health, version, APK download, landing page, addresses, QR. SPEC sections 5, 11."""
from common import ISO_RE, sha256_hex
from harness import FAKE_APK, VERSION_JSON

SEC = {"x-content-type-options": "nosniff", "referrer-policy": "no-referrer", "x-frame-options": "DENY"}


def test_health_shape(ctx):
    r = ctx.local.get("/api/health")
    assert r.status_code == 200
    j = r.json()
    assert j["ok"] is True and j["server"] == "gymbuddy" and ISO_RE.match(j["time"])
    for k, v in SEC.items():
        assert r.headers.get(k) == v, k


def test_health_open_to_lan_and_tunnel(ctx):
    assert ctx.lan.get("/api/health").status_code == 200
    assert ctx.local.get("/api/health", headers=ctx.tunnel()).status_code == 200


def test_version_contract(ctx):
    j = ctx.lan.get("/api/version").json()
    for k in ("version", "build", "apk_url", "notes", "sha256", "size", "min_build", "history", "major", "minor"):
        assert k in j, k
    assert j["version"] == VERSION_JSON["version"] and j["build"] == VERSION_JSON["build"]
    assert j["min_build"] == 40 and j["apk_url"] == "/download/gymbuddy.apk"
    assert j["major"] == ["Big thing"] and j["minor"] == ["Small thing"]
    # sha256/size are computed from the APK file when version.json has none
    assert j["sha256"] == sha256_hex(FAKE_APK) and j["size"] == len(FAKE_APK)
    assert [h["build"] for h in j["history"]] == [50, 45, 30]


def test_version_never_blocked_by_min_build(ctx):
    r = ctx.lan.get("/api/version", headers={"X-GymBuddy-Build": "1"})
    assert r.status_code == 200


def test_apk_download(ctx):
    r = ctx.lan.get("/download/gymbuddy.apk", headers={"X-GymBuddy-Build": "1"})
    assert r.status_code == 200
    assert r.content == FAKE_APK
    assert r.headers["content-type"].startswith("application/vnd.android.package-archive")
    assert "gymbuddy.apk" in r.headers.get("content-disposition", "")


def test_landing_page_headers_and_escaping(ctx):
    r = ctx.lan.get("/")
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/html")
    csp = r.headers.get("content-security-policy", "")
    for part in ("default-src 'none'", "img-src 'self'", "frame-ancestors 'none'", "form-action 'none'"):
        assert part in csp, part
    assert r.headers.get("cache-control") == "no-store"
    assert "camera=()" in r.headers.get("permissions-policy", "")
    assert "<b>notes</b>" not in r.text          # dynamic text is HTML-escaped
    assert "1.2.3" in r.text


def test_landing_page_proxied_hides_lan(ctx):
    r = ctx.local.get("/", headers=ctx.tunnel())
    assert r.status_code == 200
    assert ctx.host_ip not in r.text


def test_addresses_local_has_lan(ctx):
    j = ctx.lan.get("/api/addresses").json()
    kinds = {a["kind"]: a["url"] for a in j["addresses"]}
    assert kinds.get("lan") == f"http://{ctx.host_ip}:{ctx.port}"
    for a in j["addresses"]:
        assert a["kind"] in ("lan", "tailscale", "public", "tunnel")


def test_addresses_proxied_only_public(ctx):
    j = ctx.local.get("/api/addresses", headers=ctx.tunnel()).json()
    assert all(a["kind"] == "public" for a in j["addresses"])
    assert ctx.host_ip not in str(j)


def test_qr_png(ctx):
    r = ctx.lan.get("/qr.png?via=lan")
    assert r.status_code == 200 and r.content[:8] == b"\x89PNG\r\n\x1a\n"
    assert r.headers.get("cache-control") == "no-store"


def test_qr_proxied_without_public_address(ctx):
    r = ctx.local.get("/qr.png", headers=ctx.tunnel())
    assert r.status_code == 404
    assert r.json()["error"] == "not_available"


def test_no_openapi_or_docs(ctx):
    for p in ("/openapi.json", "/docs", "/redoc"):
        assert ctx.lan.get(p).status_code == 404, p


def test_unknown_path_404_shape(ctx):
    r = ctx.lan.get("/api/does-not-exist")
    assert r.status_code == 404 and r.json() == {"detail": "Not Found"}


def test_wrong_method_405_shape(ctx):
    r = ctx.lan.delete("/qr.png")
    assert r.status_code == 405 and r.json() == {"detail": "Method Not Allowed"}


def test_unauthenticated_api_write_is_401_before_404_405(ctx):
    # the early-401 rule (SPEC 2.4) runs before routing: any POST/PUT/PATCH/DELETE under /api/ (not /api/auth/)
    for method, path in (("DELETE", "/api/health"), ("POST", "/api/no-such-route")):
        r = ctx.lan.request(method, path)
        assert r.status_code == 401 and r.json() == {"detail": "missing or invalid token"}, path


def test_no_cors_headers(ctx):
    r = ctx.lan.get("/api/health", headers={"Origin": "https://evil.example"})
    assert "access-control-allow-origin" not in r.headers
