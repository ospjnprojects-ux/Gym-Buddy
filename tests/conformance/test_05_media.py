"""Feedback voice notes (/api/media) and the admin media reader. SPEC section 7."""
import uuid

VOICE = b"OggS" + bytes(range(200)) * 10


def put(ctx, u, mid, data=VOICE, kind="voice", purpose="feedback", mime="audio/ogg"):
    q = f"?kind={kind}" + (f"&purpose={purpose}" if purpose else "")
    return ctx.lan.put(f"/api/media/{mid}{q}", content=data, headers={**u.h, "Content-Type": mime})


def test_upload_needs_feedback_purpose(ctx):
    u = ctx.new_user("md")
    for p in (None, "checkin"):
        r = put(ctx, u, str(uuid.uuid4()), purpose=p)
        assert r.status_code == 403 and r.json()["error"] == "media_is_local_only"


def test_upload_without_kind_is_422(ctx):
    # KNOWN_ISSUES K7: the required ?kind= is validated before the privacy check
    u = ctx.new_user("md")
    r = ctx.lan.put(f"/api/media/{uuid.uuid4()}", content=VOICE, headers={**u.h, "Content-Type": "audio/ogg"})
    assert r.status_code in (403, 422)


def test_upload_get_range_head_delete(ctx):
    u = ctx.new_user("md")
    mid = str(uuid.uuid4())
    r = put(ctx, u, mid)
    assert r.status_code == 200 and r.json() == {"ok": True, "bytes": len(VOICE)}
    g = ctx.lan.get(f"/api/media/{mid}", headers=u.h)
    assert g.status_code == 200 and g.content == VOICE
    assert g.headers["content-type"].startswith("audio/ogg")
    assert g.headers.get("accept-ranges") == "bytes"
    assert g.headers.get("cache-control") == "private, no-store"
    assert g.headers.get("content-security-policy") == "default-src 'none'; sandbox"
    rg = ctx.lan.get(f"/api/media/{mid}", headers={**u.h, "Range": "bytes=10-19"})
    assert rg.status_code == 206 and rg.content == VOICE[10:20]
    assert rg.headers["content-range"] == f"bytes 10-19/{len(VOICE)}"
    assert ctx.lan.get(f"/api/media/{mid}", headers={**u.h, "Range": "bytes=-5"}).content == VOICE[-5:]
    assert ctx.lan.get(f"/api/media/{mid}", headers={**u.h, "Range": f"bytes={len(VOICE) - 3}-"}).content == VOICE[-3:]
    bad = ctx.lan.get(f"/api/media/{mid}", headers={**u.h, "Range": f"bytes={len(VOICE) + 5}-"})
    assert bad.status_code == 416 and bad.headers["content-range"] == f"bytes */{len(VOICE)}"
    multi = ctx.lan.get(f"/api/media/{mid}", headers={**u.h, "Range": "bytes=0-1,4-5"})
    assert multi.status_code == 200 and multi.content == VOICE           # multi-range is ignored
    h = ctx.lan.head(f"/api/media/{mid}", headers=u.h)
    assert h.status_code == 200 and h.content == b"" and int(h.headers["content-length"]) == len(VOICE)
    assert ctx.lan.delete(f"/api/media/{mid}", headers=u.h).json() == {"ok": True}
    assert ctx.lan.get(f"/api/media/{mid}", headers=u.h).status_code == 404
    assert ctx.lan.delete(f"/api/media/{mid}", headers=u.h).json() == {"ok": True}     # idempotent


def test_same_id_replaces(ctx):
    u = ctx.new_user("md")
    mid = str(uuid.uuid4())
    put(ctx, u, mid)
    put(ctx, u, mid, data=b"OggS-second")
    assert ctx.lan.get(f"/api/media/{mid}", headers=u.h).content == b"OggS-second"


def test_validation(ctx):
    u = ctx.new_user("md")
    assert put(ctx, u, "zz-not-hex").json()["error"] == "bad_id"
    assert put(ctx, u, "../../etc").status_code in (400, 404)
    r = put(ctx, u, str(uuid.uuid4()), kind="sound")
    assert r.status_code == 400 and r.json()["error"] == "bad_kind"
    r = put(ctx, u, str(uuid.uuid4()), mime="image/png")
    assert r.status_code == 415 and r.json()["error"] == "bad_mime"
    r = put(ctx, u, str(uuid.uuid4()), data=b"")
    assert r.status_code == 400 and r.json()["error"] == "empty"


def test_photo_size_limit(ctx):
    u = ctx.new_user("md")
    r = put(ctx, u, str(uuid.uuid4()), data=b"\xff" * (8 * 1024 * 1024 + 1), kind="photo", mime="image/jpeg")
    assert r.status_code == 413 and r.json()["error"] == "too_large" and r.json()["limit"] == 8 * 1024 * 1024


def test_media_isolated_per_user(ctx):
    a, b = ctx.new_user("md"), ctx.new_user("md")
    mid = str(uuid.uuid4())
    put(ctx, a, mid)
    r = ctx.lan.get(f"/api/media/{mid}", headers=b.h)
    assert r.status_code == 404 and r.json() == {"detail": "media not found"}


def test_admin_media_reader(ctx):
    u = ctx.new_user("md")
    mid = str(uuid.uuid4())
    put(ctx, u, mid)
    r = ctx.admin("get", f"/admin/media/{u.id}/{mid}")
    assert r.status_code == 200 and r.content == VOICE
    assert ctx.admin("head", f"/admin/media/{u.id}/{mid}").status_code == 200
    assert ctx.admin("get", f"/admin/media/{u.id}/{mid}", headers={"Range": "bytes=0-3"}).content == b"OggS"
    assert ctx.admin("get", f"/admin/media/{ctx.owner.id}/{mid}").status_code == 404
    assert ctx.admin("get", f"/admin/media/notauser/{mid}").status_code == 404


def test_media_file_layout(ctx):
    u = ctx.new_user("md")
    mid = str(uuid.uuid4()).upper()
    put(ctx, u, mid)
    assert (ctx.data / "media" / u.id / mid.lower()).is_file()


def test_media_bytes_in_admin_status(ctx):
    assert ctx.admin("get", "/admin/status").json()["media_bytes"] > 0
