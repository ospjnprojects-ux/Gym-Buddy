"""Control layer (/control/*): pairing, levels WATCH < CONTROL < FULL, transport gate, audit. SPEC section 13."""
import re

from test_07_products import JPEG, create, new_barcode

OP_PW = "fake-operator-pw-123"
_state = {}
FORBID = {"error": "forbidden", "message": "not available"}


def _operator(ctx):
    if "op" not in _state:
        name = ctx.uniq("op").replace("x", "-")
        r = ctx.admin("post", "/admin/operators", json={"name": name, "password": OP_PW})
        assert r.status_code == 200, r.text
        _state["op"] = name
    return _state["op"]


def _code(ctx):
    r = ctx.admin("post", "/admin/control/pairing")
    assert r.status_code == 200
    return r.json()["code"]


def token(ctx, level):
    """A device token at `level`, paired from this PC (local pairing is approved on the spot)."""
    key = "tok_" + level
    if key not in _state:
        r = ctx.local.post("/control/pair", json={"code": _code(ctx), "operator": _operator(ctx), "password": OP_PW,
                                                  "device_name": f"Conf {level}", "level": level})
        assert r.status_code == 200, r.text
        j = r.json()
        assert j["status"] == "approved" and j["level"] == level and j["token"].startswith("gbc_")
        _state[key] = j["token"]
        _state["dev_" + level] = j["device_id"]
    return _state[key]


def bearer(t):
    return {"Authorization": "Bearer " + t}


def settings(ctx, **kw):
    r = ctx.admin("post", "/admin/control/settings", json=kw)
    assert r.status_code == 200
    return r.json()


# ------------------------------------------------------------------------------------------- operators / pairing
def test_operator_rules(ctx):
    _operator(ctx)
    assert ctx.admin("post", "/admin/operators", json={"name": "ab", "password": OP_PW}).status_code == 400
    assert ctx.admin("post", "/admin/operators", json={"name": ctx.uniq("op2"), "password": "short"}).status_code == 400
    assert ctx.admin("post", "/admin/operators", json={"name": ctx.uniq("op3"), "password": "aaaaaaaaaaaa"}).status_code == 400
    rows = ctx.admin("get", "/admin/operators").json()
    me = [o for o in rows if o["name"] == _operator(ctx)][0]
    assert {"name", "created_at", "failed_count", "locked_until", "disabled"} <= set(me)
    assert "scrypt$" not in str(rows) and OP_PW not in str(rows)


def test_pairing_code_shape(ctx):
    j = ctx.admin("post", "/admin/control/pairing").json()
    assert re.fullmatch(r"[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{5}-[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{5}", j["code"])
    assert j["expires_in_s"] == 300 and isinstance(j["addresses"], list) and "qr_payload" in j


def test_local_pair_and_me(ctx):
    t = token(ctx, "watch")
    r = ctx.local.get("/control/me", headers=bearer(t))
    assert r.status_code == 200
    assert r.json() == {"device": "Conf watch", "operator": _operator(ctx), "level": "watch"}
    assert r.headers.get("cache-control") == "no-store"


def test_pairing_failures_are_constant(ctx):
    op = _operator(ctx)
    bad_code = ctx.local.post("/control/pair", json={"code": "AAAAA-BBBBB", "operator": op, "password": OP_PW})
    bad_pw = ctx.local.post("/control/pair", json={"code": _code(ctx), "operator": op, "password": "wrong-pw-xxxx"})
    bad_op = ctx.local.post("/control/pair", json={"code": _code(ctx), "operator": "nobody-here", "password": OP_PW})
    for r in (bad_code, bad_pw, bad_op):
        assert r.status_code == 403
        assert r.json() == {"error": "pairing_failed", "message": "pairing failed", "detail": "pairing failed"}
    # a code is single use
    code = _code(ctx)
    assert ctx.local.post("/control/pair", json={"code": code, "operator": op, "password": OP_PW}).status_code == 200
    assert ctx.local.post("/control/pair", json={"code": code, "operator": op, "password": OP_PW}).status_code == 403
    r = ctx.local.post("/control/pair", json={"code": "x", "operator": "o", "password": "p", "level": "root"})
    assert r.status_code == 422


def test_no_or_bad_token_401(ctx):
    for h in ({}, bearer("gbc_" + "A" * 43), {"Authorization": "Basic abc"}):
        r = ctx.local.get("/control/status", headers=h)
        assert r.status_code == 401
        assert r.json() == {"error": "unauthorized", "message": "missing or invalid device token",
                            "detail": "missing or invalid device token"}
        assert r.headers.get("www-authenticate") == "Bearer"


# ------------------------------------------------------------------------------------------- level matrix
ROUTES = [
    ("get", "/control/me", None, "watch"), ("get", "/control/status", None, "watch"),
    ("get", "/control/logs?n=5", None, "watch"), ("get", "/control/errors", None, "watch"),
    ("get", "/control/errors/none", None, "watch"), ("get", "/control/activity", None, "watch"),
    ("get", "/control/stats", None, "watch"), ("get", "/control/users", None, "watch"),
    ("get", "/control/audit?n=5", None, "watch"), ("get", "/control/labels", None, "watch"),
    ("get", "/control/labels/12345670", None, "watch"),
    ("get", "/control/labels/12345670/image/nutrition", None, "watch"),
    ("get", "/control/labels/12345670/image/clean", None, "watch"),
    ("get", "/control/reports", None, "watch"), ("get", "/control/reports/abcdef123456", None, "watch"),
    ("post", "/control/labels/read", {"barcode": "12345670"}, "control"),
    ("post", "/control/labels/cutout", {"barcode": "12345670"}, "control"),
    ("post", "/control/reports/ack_all", None, "control"), ("post", "/control/reports/abcdef123456/ack", None, "control"),
    ("post", "/control/errors/ack_all", None, "control"), ("post", "/control/errors/none/ack", None, "control"),
    ("post", "/control/backup", None, "control"), ("get", "/control/backups", None, "control"),
    ("get", "/control/tunnel", None, "control"), ("post", "/control/tunnel/stop", None, "control"),
    ("get", "/control/registration", None, "control"), ("post", "/control/registration", {"mode": "open"}, "control"),
    ("get", "/control/invites", None, "control"), ("post", "/control/invites", {}, "control"),
    ("post", "/control/invites/none/revoke", None, "control"),
    ("post", "/control/users/none/disabled", {"disabled": True}, "full"),
    ("post", "/control/users/none/reset-password", {"password": "abcdef123"}, "full"),
    ("get", "/control/purge/preview?user_id=none", None, "full"),
    ("post", "/control/purge", {"scope": "all", "confirm": False}, "full"),
    ("post", "/control/shutdown", None, "full"),          # never executed with a FULL token (it would stop the server)
]
RANK = {"watch": 1, "control": 2, "full": 3}


def test_level_matrix(ctx):
    bad = []
    for lv in ("watch", "control", "full"):
        t = token(ctx, lv)
        for method, path, body, need in ROUTES:
            if path == "/control/shutdown" and RANK[lv] >= RANK[need]:
                continue
            kw = {"json": body} if body is not None else {}
            r = ctx.local.request(method.upper(), path, headers=bearer(t), **kw)
            allowed = RANK[lv] >= RANK[need]
            if allowed and r.status_code in (401, 403):
                bad.append((lv, method, path, r.status_code))
            if not allowed and not (r.status_code == 403 and r.json().get("error") == "level_too_low"
                                    and r.json().get("message") == f"this device may not do that (needs {need})"):
                bad.append((lv, method, path, r.status_code))
    assert bad == [], bad


def test_every_control_route_needs_a_token(ctx):
    for method, path, body, _ in ROUTES:
        kw = {"json": body} if body is not None else {}
        assert ctx.local.request(method.upper(), path.split("?")[0], **kw).status_code == 401, path


def test_purge_needs_confirm_even_for_full(ctx):
    r = ctx.local.post("/control/purge", json={"scope": "all", "confirm": False}, headers=bearer(token(ctx, "full")))
    assert r.status_code == 400


# ------------------------------------------------------------------------------------------- mirrors
def test_mirrors_equal_admin(ctx):
    w, c = bearer(token(ctx, "watch")), bearer(token(ctx, "control"))
    assert set(ctx.local.get("/control/stats", headers=w).json()) == set(ctx.admin("get", "/admin/stats").json())
    assert set(ctx.local.get("/control/status", headers=w).json()) == set(ctx.admin("get", "/admin/status").json())
    assert {u["id"] for u in ctx.local.get("/control/users", headers=w).json()} == \
        {u["id"] for u in ctx.admin("get", "/admin/users").json()}
    assert ctx.local.get("/control/registration", headers=c).json() == ctx.admin("get", "/admin/registration").json()
    assert ctx.local.get("/control/reports", headers=w).json()["total"] == ctx.admin("get", "/admin/reports").json()["total"]
    assert set(ctx.local.get("/control/errors", headers=w).json()) == {"errors", "unacked"}
    assert set(ctx.local.get("/control/logs?n=3", headers=w).json()) == {"lines", "events", "next_seq"}
    assert ctx.local.get("/control/tunnel", headers=c).json()["state"] in ("stopped", "starting", "running", "error")


def test_control_backup_hides_host_path(ctx):
    r = ctx.local.post("/control/backup", headers=bearer(token(ctx, "control")))
    assert r.status_code == 200
    j = r.json()
    assert j["ok"] is True and re.fullmatch(r"gymbuddy-\d{8}-\d{6}(-\d+)?\.db", j["name"]) and "path" not in j
    assert (ctx.data / "backups" / j["name"]).is_file()
    b = ctx.local.get("/control/backups", headers=bearer(token(ctx, "control"))).json()
    assert any(x["name"] == j["name"] for x in b["backups"])


def test_control_labels_hide_host_paths(ctx):
    j = ctx.local.get("/control/labels", headers=bearer(token(ctx, "watch"))).json()
    assert "python" not in j["engine"] and "model_home" not in j["engine"]
    assert "\\" not in str(j["engine"])


def test_control_label_images(ctx):
    u = ctx.new_user("ci")
    bc = new_barcode()
    create(ctx, u, bc)
    ctx.lan.put(f"/api/products/{bc}/photo/nutrition", content=JPEG, headers=u.h)
    w = bearer(token(ctx, "watch"))
    r = ctx.local.get(f"/control/labels/{bc}/image/nutrition", headers=w)
    assert r.status_code == 200 and r.content == JPEG and r.headers["content-type"] == "image/jpeg"
    assert r.headers.get("content-security-policy") == "default-src 'none'; sandbox"
    r = ctx.local.get(f"/control/labels/{bc}/image/clean", headers=w)
    assert r.status_code == 404 and r.json() == {"detail": "image not found"}


def test_control_invites_and_registration(ctx):
    c = bearer(token(ctx, "control"))
    inv = ctx.local.post("/control/invites", json={"label": "via panel"}, headers=c)
    assert inv.status_code == 200 and "code" in inv.json()
    r = ctx.local.post(f"/control/invites/{inv.json()['id']}/revoke", headers=c)
    assert r.status_code == 200 and r.json()["status"] == "revoked"
    r = ctx.local.post("/control/registration", json={"mode": "open"}, headers=c)
    assert r.status_code == 200 and r.json()["mode"] == "open"


def test_control_full_user_actions(ctx):
    f = bearer(token(ctx, "full"))
    u = ctx.new_user("cf")
    r = ctx.local.post(f"/control/users/{u.id}/disabled", json={"disabled": True}, headers=f)
    assert r.status_code == 200 and r.json() == {"ok": True, "disabled": True}
    assert ctx.lan.get("/api/auth/me", headers=u.h).status_code == 401
    ctx.local.post(f"/control/users/{u.id}/disabled", json={"disabled": False}, headers=f)
    pv = ctx.local.get(f"/control/purge/preview?user_id={u.id}", headers=f)
    assert pv.status_code == 200 and "counts" in pv.json()


# ------------------------------------------------------------------------------------------- transport gate
def test_remote_off_by_default(ctx):
    s = ctx.admin("get", "/admin/control/settings").json()
    assert s["remote_control_enabled"] is False and s["allow_lan_http"] is True
    t = token(ctx, "watch")
    for r in (ctx.lan.get("/control/me", headers=bearer(t)),
              ctx.lan.post("/control/pair", json={"code": "AAAAA-BBBBB", "operator": "x", "password": "y"}),
              ctx.local.get("/control/me", headers={**bearer(t), **ctx.tunnel()})):
        assert r.status_code == 403 and {k: r.json()[k] for k in ("error", "message")} == FORBID


def test_remote_pairing_pending_approve_claim_revoke(ctx):
    try:
        settings(ctx, remote_control_enabled=True)
        op = _operator(ctx)
        r = ctx.lan.post("/control/pair", json={"code": _code(ctx), "operator": op, "password": OP_PW,
                                                "device_name": "iPad", "level": "full"})
        assert r.status_code == 200
        j = r.json()
        assert j["status"] == "pending" and j["level"] is None and "token" not in j and j["claim_secret"]
        did, sec = j["device_id"], j["claim_secret"]
        claim = {"device_id": did, "claim_secret": sec}
        assert ctx.lan.post("/control/pair/claim", json=claim).json() == {"status": "pending"}
        wrong = ctx.lan.post("/control/pair/claim", json={"device_id": did, "claim_secret": "nope"})
        assert wrong.status_code == 403 and {k: wrong.json()[k] for k in ("error", "message")} == FORBID
        panels = ctx.admin("get", "/admin/control/panels").json()
        p = [x for x in panels if x["id"] == did][0]
        assert p["status"] == "pending" and p["requested_level"] == "full"
        assert ctx.admin("post", f"/admin/control/panels/{did}/approve", json={"level": "root"}).status_code == 400
        r = ctx.admin("post", f"/admin/control/panels/{did[:6]}/approve", json={"level": "control"})
        assert r.status_code == 200 and r.json()["level"] == "control" and r.json()["status"] == "approved"
        got = ctx.lan.post("/control/pair/claim", json=claim)
        assert got.status_code == 200
        g = got.json()
        assert g["status"] == "approved" and g["level"] == "control" and g["token"].startswith("gbc_")
        assert ctx.lan.post("/control/pair/claim", json=claim).status_code == 403          # token shown once
        tk = bearer(g["token"])
        assert ctx.lan.get("/control/me", headers=tk).json()["level"] == "control"
        # plain http on the LAN can be switched off
        settings(ctx, allow_lan_http=False)
        r = ctx.lan.get("/control/me", headers=tk)
        assert r.status_code == 403 and r.json()["error"] == "https_required"
        settings(ctx, allow_lan_http=True)
        # through a tunnel: https only (every signal must say https)
        tip = ctx.tunnel_ip()
        assert ctx.local.get("/control/me", headers={**tk, "X-Forwarded-For": tip}).json()["error"] == "https_required"
        assert ctx.local.get("/control/me", headers={**tk, "X-Forwarded-For": tip,
                                                     "X-Forwarded-Proto": "https, http"}).status_code == 403
        assert ctx.local.get("/control/me", headers={**tk, "X-Forwarded-For": tip, "X-Forwarded-Proto": "https",
                                                     "Cf-Visitor": '{"scheme":"http"}'}).status_code == 403
        assert ctx.local.get("/control/me", headers={**tk, "X-Forwarded-For": tip, "X-Forwarded-Proto": "https",
                                                     "Cf-Visitor": '{"scheme":"https"}'}).status_code == 200
        # revoke applies at once
        assert ctx.admin("post", f"/admin/control/panels/{did}/revoke").status_code == 200
        assert ctx.lan.get("/control/me", headers=tk).status_code == 401
        assert ctx.lan.post("/control/pair/claim", json=claim).status_code == 403
    finally:
        settings(ctx, remote_control_enabled=False, allow_lan_http=True)


def test_failed_auth_brake_for_remote(ctx):
    try:
        settings(ctx, remote_control_enabled=True)
        h = {**ctx.tunnel(), **bearer("gbc_" + "B" * 43)}
        codes = [ctx.local.get("/control/me", headers=h).status_code for _ in range(21)]
        assert codes[:20] == [401] * 20 and codes[20] == 429
        r = ctx.local.get("/control/me", headers=h)
        assert r.json()["error"] == "rate_limited" and int(r.headers["retry-after"]) > 0
    finally:
        settings(ctx, remote_control_enabled=False)


def test_settings_validation(ctx):
    try:
        r = ctx.admin("post", "/admin/control/settings", json={"remote_control_enabled": "maybe"})
        assert r.status_code == 422
        assert ctx.admin("get", "/admin/control/settings").json()["remote_control_enabled"] is False
        # lenient boolean parsing (pydantic "lax" mode): "yes"/"on"/1 mean true -- see KNOWN_ISSUES K4
        r = ctx.admin("post", "/admin/control/settings", json={"remote_control_enabled": "yes"})
        assert r.status_code == 200 and r.json()["remote_control_enabled"] is True
    finally:
        settings(ctx, remote_control_enabled=False)


# ------------------------------------------------------------------------------------------- audit
def test_audit_rows_and_no_secrets(ctx):
    c = bearer(token(ctx, "control"))
    ctx.local.post("/control/errors/ack_all", headers=c)                     # a change -> audited
    ctx.local.get("/control/status", headers=bearer(token(ctx, "watch")))    # a successful read -> NOT audited
    ctx.local.get("/control/purge/preview", headers=c)                        # a refusal -> audited
    rows = ctx.admin("get", "/admin/control/audit?n=50").json()["audit"]
    for r in rows:
        assert set(r) == {"id", "ts", "device", "operator", "method", "route", "status", "client_kind"}
    assert rows == sorted(rows, key=lambda r: -r["id"])                         # newest first
    assert any(r["route"] == "/control/errors/ack_all" and r["method"] == "POST" and r["status"] == 200
               and r["device"] == "Conf control" and r["client_kind"] == "local" for r in rows)
    assert any(r["route"] == "/control/purge/preview" and r["status"] == 403 for r in rows)
    assert not any(r["route"] == "/control/status" and r["status"] == 200 for r in rows)
    assert any(r["route"] == "/control/users/{uid}/disabled" for r in rows)     # templates, never ids
    blob = str(ctx.admin("get", "/admin/control/audit?n=500").json())
    for t in [v for k, v in _state.items() if k.startswith("tok_")] + [OP_PW]:
        assert t not in blob
    w = ctx.local.get("/control/audit?n=1000", headers=bearer(token(ctx, "watch"))).json()["audit"]
    assert 1 <= len(w) <= 500


def test_secrets_never_in_logs_or_settings(ctx):
    text = ctx.events_text() + (ctx.data / "settings.json").read_text(encoding="utf-8")
    for t in [v for k, v in _state.items() if k.startswith("tok_")] + [OP_PW, "scrypt$"]:
        assert t not in text
