"""SPEC section 6b: account deletion ('Delete my account', Google Play). POST /api/me/delete-account (password +
typed DELETE), the /admin and /control doors, what is deleted (rows, files, backups) and what stays (other users,
shared products), idempotency and the per-account rate limit. Fake test values only."""
import base64
import sqlite3

from common import FAKE_PASSWORD, iso
from test_12_control import bearer, token

ROUTE = "/api/me/delete-account"
MARK = "conf-delete-marker-5531"


def _b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


def _seed(ctx, u, mark=MARK):
    """Synced rows, a feedback voice note, an encrypted backup item + media file, a problem report."""
    mid = "cccccccc-0000-4000-8000-%012d" % (abs(hash(u.id)) % 10 ** 12)
    r = ctx.local.put(f"/api/media/{mid}?kind=voice&purpose=feedback", content=b"v" * 32,
                      headers={**u.h, "Content-Type": "audio/mp4"})
    assert r.status_code == 200, r.text
    body = {"notes": [{"id": "n1", "title": "t", "body": mark, "updated_at": iso(2026, 11, 1)}],
            "feedback": [{"id": "fb1", "kind": "idea", "message": mark, "created_at": iso(2026, 11, 1),
                          "updated_at": iso(2026, 11, 1), "voice": [{"id": mid, "kind": "voice"}]}]}
    assert ctx.local.post("/api/sync", json=body, headers=u.h).status_code == 200
    assert ctx.local.put("/api/vault/items", json={"items": [{"id": "conf-item-1", "blob": _b64(b"x" * 20)}]},
                         headers=u.h).status_code == 200
    assert ctx.local.put("/api/vault/media/conf-media-1", content=b"y" * 50, headers=u.h).status_code == 200
    assert ctx.local.post("/api/diagnostics", json={"reports": [{"client_id": "c1", "kind": "manual",
                                                                 "message": "m"}]}, headers=u.h).status_code == 200
    return mid


def _delete(ctx, u, password=None, confirm="DELETE", headers=None):
    return ctx.local.post(ROUTE, json={"password": u.password if password is None else password, "confirm": confirm},
                          headers=u.h if headers is None else headers)


def test_delete_needs_a_valid_token(ctx):
    assert ctx.local.post(ROUTE, json={"password": FAKE_PASSWORD, "confirm": "DELETE"}).status_code == 401
    r = ctx.local.post(ROUTE, json={"password": FAKE_PASSWORD, "confirm": "DELETE"},
                       headers={"Authorization": "Bearer not-a-real-token"})
    assert r.status_code == 401 and r.headers.get("www-authenticate") == "Bearer"


def test_delete_needs_the_typed_word_and_the_password(ctx):
    u = ctx.new_user("delw")
    r = _delete(ctx, u, confirm="delete")
    assert r.status_code == 400 and r.json()["error"] == "confirm_required"
    r = _delete(ctx, u, password="wrong-but-fake-1")
    assert r.status_code == 403 and r.json()["error"] == "wrong_password"
    assert ctx.local.post(ROUTE, json={"confirm": "DELETE"}, headers=u.h).status_code == 422
    assert ctx.local.get("/api/auth/me", headers=u.h).status_code == 200  # nothing happened


def test_another_users_password_never_works(ctx):
    a, b = ctx.new_user("dela"), ctx.new_user("delb", password="other-fake-pw-2")
    r = _delete(ctx, a, password=b.password)
    assert r.status_code == 403
    assert ctx.local.get("/api/auth/me", headers=a.h).status_code == 200
    assert ctx.local.get("/api/auth/me", headers=b.h).status_code == 200


def test_delete_removes_everything_of_that_account_only(ctx):
    a, b = ctx.new_user("delx"), ctx.new_user("dely")
    mid_a, mid_b = _seed(ctx, a), _seed(ctx, b, "keep-" + MARK)
    assert ctx.local.post("/api/products", json={"barcode": "96385074", "name": "Conformance oats"},
                          headers=a.h).status_code == 200
    bk = ctx.admin("post", "/admin/backup")
    assert bk.status_code == 200
    r = _delete(ctx, a)
    assert r.status_code == 200, r.text
    j = r.json()
    assert j["ok"] is True and j["deleted"]["account"] == 1 and j["deleted"]["notes"] == 1
    assert j["deleted"]["feedback"] == 1 and j["deleted"]["vault_items"] == 1 and j["deleted"]["sessions"] >= 1
    assert j["files"]["media"] == 1 and j["files"]["vault"] == 1
    assert j["backups"]["cleaned"] >= 1 and j["backups"]["failed"] == 0
    # the account is gone
    assert ctx.local.get("/api/auth/me", headers=a.h).status_code == 401
    assert ctx.local.post("/api/auth/login", json={"username": a.username, "password": a.password}).status_code == 401
    assert a.username not in [x["username"] for x in ctx.admin("get", "/admin/users").json()]
    assert not (ctx.data / "media" / a.id).exists() and not (ctx.data / "vault" / a.id).exists()
    # the other account is untouched
    assert len(ctx.local.get("/api/notes", headers=b.h).json()) == 1
    assert ctx.local.get(f"/api/media/{mid_b}", headers=b.h).status_code == 200
    assert ctx.local.get("/api/vault/stats", headers=b.h).json()["items"] == 1
    assert (ctx.data / "vault" / b.id / "conf-media-1").is_file()
    # shared, anonymous product data stays
    assert ctx.local.get("/api/products/96385074", headers=b.h).status_code == 200
    # the database file and the backup no longer hold the account's rows or text
    con = sqlite3.connect(f"file:{(ctx.data / 'gymbuddy.db').as_posix()}?mode=ro", uri=True)
    try:
        for t in ("notes", "feedback", "media", "vault_items", "vault_media", "devices", "auth_tokens"):
            assert con.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id=?", (a.id,)).fetchone()[0] == 0, t
        assert con.execute("SELECT COUNT(*) FROM users WHERE id=?", (a.id,)).fetchone()[0] == 0
    finally:
        con.close()
    assert MARK.encode() not in (ctx.data / "gymbuddy.db").read_bytes().replace(("keep-" + MARK).encode(), b"")
    name = bk.json()["path"].replace("\\", "/").rsplit("/", 1)[-1]
    bfile = ctx.data / "backups" / name
    con = sqlite3.connect(f"file:{bfile.as_posix()}?mode=ro", uri=True)
    try:
        assert con.execute("SELECT COUNT(*) FROM users WHERE id=?", (a.id,)).fetchone()[0] == 0
        assert con.execute("SELECT COUNT(*) FROM users WHERE id=?", (b.id,)).fetchone()[0] == 1
    finally:
        con.close()
    assert MARK.encode() not in bfile.read_bytes().replace(("keep-" + MARK).encode(), b"")
    assert mid_a  # (seeded, gone with the folder)


def test_delete_is_idempotent(ctx):
    u = ctx.new_user("delz")
    assert _delete(ctx, u).status_code == 200
    r = _delete(ctx, u)
    assert r.status_code == 401  # the token went with the account: nothing left to delete
    assert ctx.admin("post", f"/admin/users/{u.id}/delete", json={"confirm": "DELETE"}).status_code == 404


def test_delete_rate_limit_per_account(ctx):
    u = ctx.new_user("delr")
    codes = [_delete(ctx, u, password="wrong-but-fake-1").status_code for _ in range(5)]
    assert codes == [403] * 5
    r = _delete(ctx, u)  # even the right password is refused while braked
    assert r.status_code == 429 and r.json()["error"] == "rate_limited" and int(r.headers["retry-after"]) > 0
    assert ctx.local.get("/api/auth/me", headers=u.h).status_code == 200


def test_delete_is_not_behind_the_update_gate(ctx):
    u = ctx.new_user("delg")
    r = ctx.local.post(ROUTE, json={"password": u.password, "confirm": "DELETE"},
                       headers={**u.h, "X-GymBuddy-Build": "1"})  # below min_build 40
    assert r.status_code == 200


def test_admin_door(ctx):
    u = ctx.new_user("delad")
    assert ctx.admin("post", f"/admin/users/{u.id}/delete", json={"confirm": "yes"}).status_code == 400
    assert ctx.admin("post", "/admin/users/" + "0" * 32 + "/delete", json={"confirm": "DELETE"}).status_code == 404
    assert ctx.lan.post(f"/admin/users/{u.id}/delete", json={"confirm": "DELETE"}, headers=ctx.A).status_code == 403
    r = ctx.admin("post", f"/admin/users/{u.id}/delete", json={"confirm": "DELETE"})
    assert r.status_code == 200 and r.json()["deleted"]["account"] == 1
    assert ctx.local.get("/api/auth/me", headers=u.h).status_code == 401


def test_control_door_needs_full(ctx):
    u = ctx.new_user("delct")
    r = ctx.local.post(f"/control/users/{u.id}/delete", json={"confirm": "DELETE"}, headers=bearer(token(ctx, "control")))
    assert r.status_code == 403 and r.json()["error"] == "level_too_low"
    r = ctx.local.post(f"/control/users/{u.id}/delete", json={"confirm": "DELETE"}, headers=bearer(token(ctx, "full")))
    assert r.status_code == 200 and r.json()["deleted"]["account"] == 1
    assert ctx.local.get("/api/auth/me", headers=u.h).status_code == 401


def test_delete_audit_line_has_no_personal_content(ctx):
    u = ctx.new_user("delau")
    assert _delete(ctx, u).status_code == 200
    text = ctx.wait(lambda: (lambda t: t if "account deleted by the account holder" in t else None)(ctx.events_text()))
    assert text and u.username not in text and u.id not in text
