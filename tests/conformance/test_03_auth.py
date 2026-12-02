"""Auth, registration policy, invites, sessions/devices. SPEC section 4 (+ 8 devices, 10 users)."""
import re

from common import FAKE_PASSWORD, HEX16, HEX32, User


def _reg(ctx, client, name, pw=FAKE_PASSWORD, headers=None, **extra):
    return client.post("/api/auth/register", json={"username": name, "password": pw, **extra}, headers=headers or {})


def test_register_shape(ctx):
    name = ctx.uniq("shape")
    r = _reg(ctx, ctx.local, name, device_name="Pixel 9")
    assert r.status_code == 200
    j = r.json()
    assert set(j) == {"token", "user", "device"}
    assert HEX32.match(j["user"]["id"]) and j["user"]["username"] == name
    assert HEX16.match(j["device"]["id"]) and j["device"]["name"] == "Pixel 9"
    assert re.fullmatch(r"[A-Za-z0-9_-]{43}", j["token"])


def test_username_normalised_and_validated(ctx):
    name = ctx.uniq("Mixed")
    r = _reg(ctx, ctx.local, "  " + name + "  ")
    assert r.status_code == 200 and r.json()["user"]["username"] == name.lower()
    for bad in ("ab", "x" * 33, "has space", "bad!char", "émile"):
        r = _reg(ctx, ctx.local, bad)
        assert r.status_code == 400, bad
        assert r.json() == {"detail": "username must be 3-32 chars of a-z 0-9 _ ."}


def test_password_length_rules(ctx):
    for pw in ("12345", "x" * 257):
        r = _reg(ctx, ctx.local, ctx.uniq("pw"), pw=pw)
        assert r.status_code == 400 and r.json() == {"detail": "password must be 6-256 characters"}


def test_duplicate_username_409(ctx):
    r = _reg(ctx, ctx.local, ctx.owner.username)
    assert r.status_code == 409 and r.json() == {"detail": "username already taken"}


def test_device_name_header_and_cleaning(ctx):
    r = ctx.local.post("/api/auth/register", json={"username": ctx.uniq("dn"), "password": FAKE_PASSWORD},
                       headers={"X-GymBuddy-Device-Name": "Head\x01er  Phone"})
    assert r.json()["device"]["name"] == "Header  Phone"
    r = _reg(ctx, ctx.local, ctx.uniq("dn"), device_name="   ")
    assert r.json()["device"]["name"] == "Unknown device"
    r = _reg(ctx, ctx.local, ctx.uniq("dn"), device_name="x" * 100)
    assert len(r.json()["device"]["name"]) == 64


def test_login_and_me(ctx):
    u = ctx.new_user("login")
    r = ctx.lan.post("/api/auth/login", json={"username": u.username, "password": u.password, "device_name": "Tab"})
    assert r.status_code == 200
    j = r.json()
    assert j["user"] == {"id": u.id, "username": u.username} and j["device"]["name"] == "Tab"
    assert j["token"] != u.token and j["device"]["id"] != u.device_id      # a new token and a new device each time
    me = ctx.lan.get("/api/auth/me", headers={"Authorization": "Bearer " + j["token"]})
    assert me.status_code == 200 and me.json() == {"id": u.id, "username": u.username}


def test_login_failures_same_text(ctx):
    u = ctx.new_user("lf")
    a = ctx.local.post("/api/auth/login", json={"username": u.username, "password": "wrong-pw-xx"})
    b = ctx.local.post("/api/auth/login", json={"username": ctx.uniq("nobody"), "password": "wrong-pw-xx"})
    assert a.status_code == b.status_code == 401
    assert a.json() == b.json() == {"detail": "invalid username or password"}


def test_login_case_insensitive_username(ctx):
    u = ctx.new_user("case")
    r = ctx.local.post("/api/auth/login", json={"username": u.username.upper(), "password": u.password})
    assert r.status_code == 200


def test_logout_kills_token(ctx):
    u = ctx.new_user("lo")
    assert ctx.lan.post("/api/auth/logout", headers=u.h).json() == {"ok": True}
    assert ctx.lan.get("/api/auth/me", headers=u.h).status_code == 401


def test_failed_login_brake(ctx):
    u = ctx.new_user("brake")
    t = ctx.tunnel()
    codes = [ctx.local.post("/api/auth/login", json={"username": u.username, "password": "wrong-pw-xx"},
                            headers=t).status_code for _ in range(6)]
    assert codes[:5] == [401] * 5 and codes[5] == 429
    r = ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password}, headers=t)
    assert r.status_code == 429
    assert r.json() == {"detail": "too many failed logins, try again in a minute"}
    assert r.headers.get("retry-after") == "60"
    # another address is not affected
    assert ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password},
                          headers=ctx.tunnel()).status_code == 200


def test_register_rate_limit_per_ip(ctx):
    t = ctx.tunnel()
    codes = [_reg(ctx, ctx.local, ctx.uniq("rl"), headers=t).status_code for _ in range(6)]
    assert codes[:5] == [200] * 5, codes
    assert codes[5] == 429
    r = _reg(ctx, ctx.local, ctx.uniq("rl"), headers=t)
    assert r.status_code == 429 and int(r.headers["retry-after"]) > 0


def test_local_register_not_rate_limited(ctx):
    for _ in range(7):
        assert _reg(ctx, ctx.local, ctx.uniq("loc")).status_code == 200


def test_registration_modes_and_invites(ctx):
    try:
        r = ctx.admin("post", "/admin/registration", json={"mode": "closed"})
        assert r.status_code == 200 and r.json()["mode"] == "closed" and r.json()["explicit"] is True
        assert set(r.json()["modes"]) == {"open", "invite", "closed"}
        r = _reg(ctx, ctx.local, ctx.uniq("cl"))
        assert r.status_code == 403 and r.json()["error"] == "registration_closed"
        assert set(r.json()) >= {"error", "message", "detail"}

        ctx.admin("post", "/admin/registration", json={"mode": "invite"})
        r = _reg(ctx, ctx.local, ctx.uniq("iv"))
        assert r.status_code == 403 and r.json()["error"] == "invite_required"
        r = _reg(ctx, ctx.local, ctx.uniq("iv"), invite_code="ZZZZZZZZ")
        assert r.status_code == 403 and r.json()["error"] == "invite_invalid"

        inv = ctx.admin("post", "/admin/invites", json={"label": "for\x01 a friend", "expires_in_hours": 24}).json()
        assert re.fullmatch(r"[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{8}", inv["code"])
        assert inv["hint"] == inv["code"][:2] + "******" and inv["status"] == "active"
        assert inv["label"] == "for a friend"
        lst = ctx.admin("get", "/admin/invites").json()
        mine = [i for i in lst if i["id"] == inv["id"]][0]
        assert "code" not in mine                      # the code is shown once only
        # input normalisation: lower case, spaces and dashes are accepted
        messy = inv["code"][:4].lower() + "-" + inv["code"][4:] + " "
        r = _reg(ctx, ctx.local, ctx.uniq("iv"), invite_code=messy)
        assert r.status_code == 200, r.text
        r = _reg(ctx, ctx.local, ctx.uniq("iv"), invite_code=inv["code"])
        assert r.status_code == 403 and r.json()["error"] == "invite_invalid"     # single use
        used = [i for i in ctx.admin("get", "/admin/invites").json() if i["id"] == inv["id"]][0]
        assert used["status"] == "used" and used["used_at"]

        inv2 = ctx.admin("post", "/admin/invites", json={}).json()
        rv = ctx.admin("post", f"/admin/invites/{inv2['id']}/revoke")
        assert rv.status_code == 200 and rv.json()["status"] == "revoked"
        assert ctx.admin("delete", f"/admin/invites/{inv2['id']}").status_code == 200     # idempotent twin
        assert ctx.admin("delete", "/admin/invites/ffffffffffffffff").status_code == 404
        r = _reg(ctx, ctx.local, ctx.uniq("iv"), invite_code=inv2["code"])
        assert r.status_code == 403 and r.json()["error"] == "invite_invalid"
        assert ctx.admin("post", "/admin/invites", json={"expires_in_hours": 9000}).status_code == 400
        assert ctx.admin("post", "/admin/registration", json={"mode": "bogus"}).status_code == 400
    finally:
        ctx.admin("post", "/admin/registration", json={"mode": "open"})


def test_duplicate_username_does_not_consume_invite(ctx):
    try:
        ctx.admin("post", "/admin/registration", json={"mode": "invite"})
        inv = ctx.admin("post", "/admin/invites", json={}).json()
        r = _reg(ctx, ctx.local, ctx.owner.username, invite_code=inv["code"])
        assert r.status_code == 409
        assert _reg(ctx, ctx.local, ctx.uniq("keep"), invite_code=inv["code"]).status_code == 200
    finally:
        ctx.admin("post", "/admin/registration", json={"mode": "open"})


def test_invite_single_use_under_concurrency(ctx):
    from concurrent.futures import ThreadPoolExecutor
    try:
        ctx.admin("post", "/admin/registration", json={"mode": "invite"})
        code = ctx.admin("post", "/admin/invites", json={}).json()["code"]
        names = [ctx.uniq("race") for _ in range(6)]
        with ThreadPoolExecutor(6) as ex:
            codes = list(ex.map(lambda n: _reg(ctx, ctx.local, n, invite_code=code).status_code, names))
        assert sorted(codes) == [200] + [403] * 5, codes
    finally:
        ctx.admin("post", "/admin/registration", json={"mode": "open"})


def test_disable_user(ctx):
    u = ctx.new_user("dis")
    r = ctx.admin("post", f"/admin/users/{u.id}/disabled", json={"disabled": True})
    assert r.status_code == 200 and r.json() == {"ok": True, "disabled": True}
    assert ctx.lan.get("/api/auth/me", headers=u.h).status_code == 401
    r = ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password})
    assert r.status_code == 403 and r.json() == {"detail": "this account has been disabled by the server owner"}
    ctx.admin("post", f"/admin/users/{u.id}/disabled", json={"disabled": False})
    assert ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password}).status_code == 200
    assert ctx.admin("post", "/admin/users/nope/disabled", json={"disabled": True}).status_code == 404


def test_reset_password_revokes_everything(ctx):
    u = ctx.new_user("rp")
    assert ctx.admin("post", f"/admin/users/{u.id}/reset-password", json={"password": "12345"}).status_code == 400
    r = ctx.admin("post", f"/admin/users/{u.id}/reset-password", json={"password": "new-fake-pw-2"})
    assert r.status_code == 200 and r.json() == {"ok": True}
    r = ctx.lan.get("/api/workouts", headers=u.h)
    assert r.status_code == 401
    assert ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password}).status_code == 401
    assert ctx.local.post("/api/auth/login", json={"username": u.username, "password": "new-fake-pw-2"}).status_code == 200


def test_devices_list_and_sign_out(ctx):
    u = ctx.new_user("dev")
    j2 = ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password,
                                                 "device_name": "Second"}).json()
    other = User(j2, u.password)
    r = ctx.lan.get("/api/devices", headers=u.h)
    assert r.status_code == 200
    devs = r.json()["devices"]
    assert {d["id"] for d in devs} == {u.device_id, other.device_id}
    for d in devs:
        assert set(d) == {"id", "name", "created_at", "last_seen_at", "current"}
        assert d["current"] == (d["id"] == u.device_id)
    assert ctx.lan.delete(f"/api/devices/{other.device_id}", headers=u.h).status_code == 200
    r = ctx.lan.get("/api/workouts", headers=other.h)
    assert r.status_code == 401 and r.json()["error"] == "device_revoked"
    assert r.json()["message"] == "this phone was signed out; log in again"
    assert r.headers.get("www-authenticate") == "Bearer"
    r = ctx.lan.post("/api/sync", json={}, headers=other.h)            # early 401 path says the same
    assert r.status_code == 401 and r.json()["error"] == "device_revoked"
    assert r.json()["message"] == "this phone was signed out; log in again"
    # (`detail` differs between the two paths in the Python server; see docs/api/KNOWN_ISSUES.md)
    stranger = ctx.new_user("strange")
    r = ctx.lan.delete(f"/api/devices/{u.device_id}", headers=stranger.h)
    assert r.status_code == 404 and r.json()["error"] == "not_found"


def test_admin_users_shape(ctx):
    rows = ctx.admin("get", "/admin/users").json()
    me = [r for r in rows if r["id"] == ctx.owner.id][0]
    for k in ("id", "username", "created_at", "last_seen", "notes", "sessions", "planned", "running", "done",
              "routines", "disabled", "contrib_products", "contrib_photos", "last_contrib_at", "feedback_new",
              "vault_items", "vault_bytes", "vault_media_bytes", "vault_last_upload_at", "recovery_exists",
              "recovery_locked", "devices"):
        assert k in me, k
    assert "pw_hash" not in str(rows) and "scrypt$" not in str(rows)


def test_admin_devices(ctx):
    u = ctx.new_user("adev")
    rows = ctx.admin("get", "/admin/devices").json()
    assert any(d["id"] == u.device_id for d in (rows["devices"] if isinstance(rows, dict) else rows))
    r = ctx.admin("post", f"/admin/devices/{u.device_id}/revoke")
    assert r.status_code == 200
    assert ctx.lan.get("/api/workouts", headers=u.h).json()["error"] == "device_revoked"
