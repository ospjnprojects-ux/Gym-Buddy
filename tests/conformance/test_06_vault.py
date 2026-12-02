"""Encrypted vault: opaque items, change feed, stats, purge, resumable media, recovery package. SPEC section 8."""
import base64
import hashlib
import os

from common import b64

MB = 1024 * 1024


def put_items(ctx, u, items):
    return ctx.lan.put("/api/vault/items", json={"items": items}, headers=u.h)


def test_items_roundtrip_bytes_exact(ctx):
    u = ctx.new_user("vt")
    blobs = {f"item-{i:04d}": os.urandom(100 + i) for i in range(3)}
    r = put_items(ctx, u, [{"id": k, "blob": b64(v)} for k, v in blobs.items()])
    assert r.status_code == 200 and r.json() == {"accepted": 3, "seq_max": 3}
    j = ctx.lan.get("/api/vault/changes?since=0", headers=u.h).json()
    assert set(j) == {"items", "next_seq", "more"}
    assert [i["seq"] for i in j["items"]] == [1, 2, 3] and j["next_seq"] == 3 and j["more"] is False
    for it in j["items"]:
        assert base64.b64decode(it["blob"]) == blobs[it["id"]]


def test_urlsafe_base64_accepted_output_standard(ctx):
    u = ctx.new_user("vt")
    data = bytes([251, 255, 254]) * 10
    urlsafe = base64.urlsafe_b64encode(data).decode().rstrip("=")
    assert put_items(ctx, u, [{"id": "urlsafe-1", "blob": urlsafe}]).status_code == 200
    it = ctx.lan.get("/api/vault/changes", headers=u.h).json()["items"][0]
    assert it["blob"] == base64.b64encode(data).decode()


def test_upsert_keeps_latest_and_new_seq(ctx):
    u = ctx.new_user("vt")
    put_items(ctx, u, [{"id": "same-id-1", "blob": b64(b"one")}])
    r = put_items(ctx, u, [{"id": "same-id-1", "blob": b64(b"two")}])
    assert r.json() == {"accepted": 1, "seq_max": 2}
    j = ctx.lan.get("/api/vault/changes?since=0", headers=u.h).json()
    assert len(j["items"]) == 1 and j["items"][0]["seq"] == 2 and base64.b64decode(j["items"][0]["blob"]) == b"two"
    assert ctx.lan.get("/api/vault/changes?since=2", headers=u.h).json() == {"items": [], "next_seq": 2, "more": False}


def test_paging_limit(ctx):
    u = ctx.new_user("vt")
    put_items(ctx, u, [{"id": f"page-{i:03d}", "blob": b64(b"x")} for i in range(5)])
    j = ctx.lan.get("/api/vault/changes?since=0&limit=2", headers=u.h).json()
    assert len(j["items"]) == 2 and j["more"] is True and j["next_seq"] == 2
    j = ctx.lan.get(f"/api/vault/changes?since={j['next_seq']}&limit=0", headers=u.h).json()
    assert len(j["items"]) == 1                     # limit clamped to >= 1


def test_item_validation(ctx):
    u = ctx.new_user("vt")
    assert put_items(ctx, u, [{"id": "short", "blob": b64(b"x")}]).json()["error"] == "bad_id"
    assert put_items(ctx, u, [{"id": "valid-id-1", "blob": "!!!"}]).json()["error"] == "bad_blob"
    assert put_items(ctx, u, [{"id": "valid-id-1", "blob": ""}]).json()["error"] == "bad_blob"
    r = put_items(ctx, u, [{"id": f"many-{i:04d}", "blob": b64(b"x")} for i in range(101)])
    assert r.status_code == 413 and r.json()["error"] == "too_many_items" and r.json()["limit"] == 100
    r = put_items(ctx, u, [{"id": "big-item-1", "blob": b64(b"x" * (MB + 1))}])
    assert r.status_code == 413 and r.json()["error"] == "item_too_large"
    assert put_items(ctx, u, []).json() == {"accepted": 0, "seq_max": 0}
    for k in ("error", "message", "detail"):
        assert k in put_items(ctx, u, [{"id": "short", "blob": b64(b"x")}]).json()


def test_isolation(ctx):
    a, b = ctx.new_user("vt"), ctx.new_user("vt")
    put_items(ctx, a, [{"id": "secret-item", "blob": b64(b"aaaa")}])
    assert ctx.lan.get("/api/vault/changes", headers=b.h).json()["items"] == []


def test_stats_and_purge(ctx):
    u = ctx.new_user("vt")
    put_items(ctx, u, [{"id": "stat-item-1", "blob": b64(b"12345")}])
    s = ctx.lan.get("/api/vault/stats", headers=u.h).json()
    assert set(s) == {"items", "bytes", "media_bytes", "last_seq", "last_upload_at", "quota"}
    assert s["items"] == 1 and s["bytes"] == 5 and s["last_seq"] == 1
    r = ctx.lan.request("DELETE", "/api/vault", json={"confirm": "yes"}, headers=u.h)
    assert r.status_code == 400 and r.json()["error"] == "confirm_required"
    r = ctx.lan.request("DELETE", "/api/vault", json={"confirm": "PURGE"}, headers=u.h)
    assert r.status_code == 200 and r.json()["ok"] is True and r.json()["deleted_items"] == 1
    s = ctx.lan.get("/api/vault/stats", headers=u.h).json()
    assert s["items"] == 0 and s["last_seq"] == 1                     # seq is never reused
    assert put_items(ctx, u, [{"id": "after-purge", "blob": b64(b"z")}]).json()["seq_max"] == 2


def test_media_single_shot_and_range(ctx):
    u = ctx.new_user("vm")
    data = os.urandom(5000)
    r = ctx.lan.put("/api/vault/media/media-one-1", content=data, headers=u.h)
    assert r.status_code == 200 and r.json() == {"ok": True, "received": 5000, "complete": True, "bytes": 5000}
    g = ctx.lan.get("/api/vault/media/media-one-1", headers=u.h)
    assert g.content == data and g.headers.get("x-vault-complete") == "1"
    assert g.headers["content-type"].startswith("application/octet-stream")
    assert ctx.lan.get("/api/vault/media/media-one-1", headers={**u.h, "Range": "bytes=0-9"}).content == data[:10]
    assert (ctx.data / "vault" / u.id / "media-one-1").read_bytes() == data       # stored verbatim
    assert ctx.lan.delete("/api/vault/media/media-one-1", headers=u.h).json() == {"ok": True}
    assert ctx.lan.get("/api/vault/media/media-one-1", headers=u.h).status_code == 404


def test_media_resumable_chunks(ctx):
    u = ctx.new_user("vm")
    data = os.urandom(3000)
    mid = "chunked-media-1"

    def chunk(s, e, body=None):
        return ctx.lan.put(f"/api/vault/media/{mid}", content=body if body is not None else data[s:e + 1],
                           headers={**u.h, "Content-Range": f"bytes {s}-{e}/3000"})
    r = chunk(0, 999)
    assert r.json() == {"ok": True, "received": 1000, "complete": False}
    h = ctx.lan.head(f"/api/vault/media/{mid}", headers=u.h)
    assert h.status_code == 200 and h.headers["x-vault-complete"] == "0" and h.headers["x-vault-received"] == "1000"
    assert ctx.lan.get(f"/api/vault/media/{mid}", headers=u.h).status_code == 404       # partial is not served
    r = chunk(1500, 1999)
    assert r.status_code == 409 and r.json()["error"] == "offset_mismatch" and r.json()["received"] == 1000
    r = chunk(1000, 1999, body=b"short")
    assert r.status_code == 400 and r.json()["error"] == "length_mismatch"
    assert chunk(1000, 1999).json()["received"] == 2000
    r = chunk(2000, 2999)
    assert r.json() == {"ok": True, "received": 3000, "complete": True, "bytes": 3000}
    assert ctx.lan.get(f"/api/vault/media/{mid}", headers=u.h).content == data
    h = ctx.lan.head(f"/api/vault/media/{mid}", headers=u.h)
    assert h.headers["x-vault-complete"] == "1" and h.headers["x-vault-received"] == "3000"


def test_media_bad_range_and_too_large(ctx):
    u = ctx.new_user("vm")
    r = ctx.lan.put("/api/vault/media/badrange-1", content=b"abc", headers={**u.h, "Content-Range": "bytes x-y/z"})
    assert r.status_code == 400 and r.json()["error"] == "bad_range"
    r = ctx.lan.put("/api/vault/media/huge-file-1", content=b"abc",
                    headers={**u.h, "Content-Range": f"bytes 0-2/{257 * MB}"})
    assert r.status_code == 413 and r.json()["error"] == "too_large"
    assert ctx.lan.get("/api/vault/media/x", headers=u.h).status_code == 404


def test_recovery_package(ctx):
    u = ctx.new_user("rc")
    auth, proof = os.urandom(32), os.urandom(32)
    body = {"salt": b64(os.urandom(16)), "params": {"alg": "argon2id", "m": 65536}, "authToken": b64(auth),
            "blob": b64(b"wrapped-key-blob"), "secret": b64(os.urandom(32)), "proof": b64(proof)}
    st = ctx.lan.get("/api/vault/recovery/status", headers=u.h).json()
    assert st == {"exists": False, "version": 0, "locked_until": None, "fails": 0, "retry_after": 0, "permanent": False}
    r = ctx.lan.post("/api/vault/recovery/unlock", json={"authToken": b64(auth)}, headers=u.h)
    assert r.status_code == 404 and r.json()["error"] == "no_recovery"
    nop = dict(body)
    nop.pop("proof")
    assert ctx.lan.put("/api/vault/recovery", json=nop, headers=u.h).json()["error"] == "proof_required"
    r = ctx.lan.put("/api/vault/recovery", json=body, headers=u.h)
    assert r.status_code == 200 and r.json()["version"] == 1
    st = ctx.lan.get("/api/vault/recovery/status", headers=u.h).json()
    assert st["exists"] is True and st["salt"] == body["salt"] and st["params"] == body["params"]
    ok = ctx.lan.post("/api/vault/recovery/unlock", json={"authToken": b64(auth)}, headers=u.h)
    assert ok.status_code == 200
    j = ok.json()
    assert set(j) >= {"salt", "params", "blob", "secret", "version"}
    assert base64.b64decode(j["blob"]) == b"wrapped-key-blob" and j["secret"] == body["secret"]
    # replacing needs the stored proof
    r = ctx.lan.put("/api/vault/recovery", json={**body, "proof": b64(os.urandom(32))}, headers=u.h)
    assert r.status_code == 403 and r.json()["error"] == "bad_proof"
    r = ctx.lan.put("/api/vault/recovery", json=body, headers=u.h)
    assert r.status_code == 200 and r.json()["version"] == 2
    # wrong guesses: identical answers, lock after 5
    codes = []
    for i in range(5):
        w = ctx.lan.post("/api/vault/recovery/unlock", json={"authToken": b64(hashlib.sha256(b"%d" % i).digest())},
                         headers=u.h)
        codes.append(w.status_code)
        if w.status_code == 401:
            assert w.json()["error"] == "wrong_pin" and set(w.json()) >= {"fails", "retry_after", "permanent"}
    assert codes[:4] == [401] * 4
    r = ctx.lan.post("/api/vault/recovery/unlock", json={"authToken": b64(auth)}, headers=u.h)
    assert r.status_code == 429 and r.json()["error"] == "locked" and r.json()["retry_after"] > 0
    # KNOWN_ISSUES K2: the Python server sends no Retry-After header on this 429 (body only); a port may add it
    if "retry-after" in r.headers:
        assert int(r.headers["retry-after"]) >= 1
    # the owner can unlock from the PC
    assert ctx.admin("post", f"/admin/vault/{u.id}/recovery/unlock").status_code == 200
    assert ctx.lan.post("/api/vault/recovery/unlock", json={"authToken": b64(auth)}, headers=u.h).status_code == 200
    assert ctx.lan.request("DELETE", "/api/vault/recovery", json={"proof": b64(b"x" * 32)},
                           headers=u.h).status_code == 403
    assert ctx.lan.request("DELETE", "/api/vault/recovery", json={"proof": b64(proof)}, headers=u.h).json() == {"ok": True}


def test_vault_never_in_admin_or_logs(ctx):
    u = ctx.new_user("vl")
    marker = b"VAULT-PLAINTEXT-MARKER-should-not-leak"
    put_items(ctx, u, [{"id": "leak-check-1", "blob": b64(marker)}])
    s = ctx.admin("get", "/admin/vault/stats")
    assert s.status_code == 200 and b64(marker) not in s.text and "leak-check-1" not in s.text
    text = ctx.events_text()
    assert "leak-check-1" not in text and b64(marker) not in text


def test_admin_vault_purge(ctx):
    u = ctx.new_user("vp")
    put_items(ctx, u, [{"id": "admin-purge-1", "blob": b64(b"x")}])
    assert ctx.admin("post", f"/admin/vault/{u.id}/purge", json={"confirm": "no"}).status_code == 400
    assert ctx.admin("post", f"/admin/vault/{u.id}/purge", json={"confirm": "PURGE"}).status_code == 200
    assert ctx.lan.get("/api/vault/stats", headers=u.h).json()["items"] == 0


def test_vault_426(ctx):
    u = ctx.new_user("v426")
    r = ctx.lan.get("/api/vault/stats", headers={**u.h, "X-GymBuddy-Build": "2"})
    assert r.status_code == 426 and r.json()["error"] == "update_required"
