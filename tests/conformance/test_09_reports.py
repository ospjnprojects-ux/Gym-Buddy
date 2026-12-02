"""Problem reports (/api/diagnostics; the server RE-REDACTS everything) and label corrections. SPEC section 16."""
import hashlib

# golden redaction vectors: phone text -> what the server stores and shows (must match exactly)
REDACTION = [
    ("auth Bearer abc.DEF-123 end", "auth Bearer <token> end"),
    ("see https://x.example/p?q=1 now", "see <url> now"),
    ("mail me@example.com", "mail <email>"),
    ("C:\\Users\\someone\\Documents\\x.txt", "C:\\Users\\<user>\\Documents\\x.txt"),
    ("/home/bob/app.log", "/home/<user>/app.log"),
    ("/storage/emulated/0/DCIM/a.jpg", "/storage/<path>"),
    ("/data/user/0/com.gymbuddy.app/files/db", "/data/<app>/<path>"),
    ("password=hunter22 pin: 1234", "password=<redacted> pin: <redacted>"),
    ("id 123e4567-e89b-12d3-a456-426614174000", "id <id>"),
    ("hex 0123456789abcdef0123", "hex <id>"),
    ("peer 10.1.2.3:8000", "peer <ip>"),
    ("barcode 8901234567890 and 890 123 456 789", "barcode <number> and <number>"),
    ("host foo.tail1234.ts.net", "host <host>"),
    ("tok abcdefghij1234567890XYZ", "tok <token>"),
    ("ipv6 fe80::1:2:3:4", "ipv6 <ip>"),
    ("ctl\x00chars\x07here\nnewline", "ctl chars here\nnewline"),
]


def post(ctx, u, reports, headers=None):
    return ctx.lan.post("/api/diagnostics", json={"reports": reports}, headers={**u.h, **(headers or {})})


def groups(ctx):
    return {g["fingerprint"]: g for g in ctx.admin("get", "/admin/reports").json()["reports"]}


def test_redaction_golden_vectors(ctx):
    u = ctx.new_user("dg")
    tag = ctx.uniq("red")
    reps = [{"client_id": f"{tag}-{i}", "kind": "error", "message": m, "fingerprint": f"{tag}-fp-{i}"}
            for i, (m, _) in enumerate(REDACTION)]
    r = post(ctx, u, reps)
    assert r.status_code == 200 and r.json() == {"accepted": len(reps), "duplicates": 0, "rejected": 0}
    g = groups(ctx)
    for i, (_, want) in enumerate(REDACTION):
        assert g[f"{tag}-fp-{i}"]["message"] == want, (i, g[f"{tag}-fp-{i}"]["message"])


def test_server_own_address_and_admin_token_redacted(ctx):
    u = ctx.new_user("dg")
    tag = ctx.uniq("own")
    reps = [{"client_id": f"{tag}-1", "kind": "error", "fingerprint": f"{tag}-a", "message": f"lan {ctx.host_ip} here"},
            {"client_id": f"{tag}-2", "kind": "error", "fingerprint": f"{tag}-b",
             "message": "admintok " + ctx.A["X-Admin-Token"], "stack": "at " + ctx.A["X-Admin-Token"]}]
    post(ctx, u, reps)
    g = groups(ctx)
    assert g[f"{tag}-a"]["message"] == "lan <server> here"
    assert g[f"{tag}-b"]["message"] == "admintok <server>"
    d = ctx.admin("get", f"/admin/reports/{g[f'{tag}-b']['id']}").json()
    assert ctx.A["X-Admin-Token"] not in str(d)


def test_report_group_id_and_detail_shape(ctx):
    u = ctx.new_user("dg")
    fp = ctx.uniq("shapefp")
    rep = {"client_id": ctx.uniq("cid"), "kind": "crash", "fingerprint": fp, "error_type": "StateError",
           "message": "boom", "stack": "#0 main.dart:10", "screen": "home/settings", "app_version": "1.2.3",
           "build": 50, "android": "16 (SDK 36)", "device_model": "SM-X000", "memory": {"free_mb": 300, "total_mb": 6000},
           "breadcrumbs": [{"t": "2026-03-01T10:00:00Z", "kind": "nav", "name": "home"}, "junk"],
           "occurred_at": "2026-03-01T10:00:00Z", "unknown_key": "ignored"}
    post(ctx, u, [rep])
    g = groups(ctx)[fp]
    assert g["id"] == hashlib.sha256(("gymbuddy-diag:" + fp).encode()).hexdigest()[:12]
    for k in ("id", "fingerprint", "kind", "error_type", "message", "screen", "first_seen", "last_seen",
              "last_received", "count", "devices", "app_versions", "acked", "acked_at"):
        assert k in g, k
    assert g["kind"] == "crash" and g["count"] == 1 and g["app_versions"] == ["1.2.3"] and g["acked"] is False
    assert g["first_seen"] == "2026-03-01T10:00:00.000000Z"
    d = ctx.admin("get", f"/admin/reports/{g['id']}").json()
    assert d["stack"] == "#0 main.dart:10" and d["memory"] == {"free_mb": 300, "total_mb": 6000}
    assert d["breadcrumbs"] == [{"t": "2026-03-01T10:00:00.000000Z", "kind": "nav", "name": "home"}]
    assert d["occurrences"][0]["device_model"] == "SM-X000" and d["occurrences"][0]["build"] == 50
    assert d["android_versions"] == [{"value": "16 (SDK 36)", "count": 1}]
    # id prefix (>= 6 chars) also finds it; bad ids 404
    assert ctx.admin("get", f"/admin/reports/{g['id'][:7]}").json()["id"] == g["id"]
    r = ctx.admin("get", "/admin/reports/zzzz")
    assert r.status_code == 404 and r.json() == {"detail": "no such report"}


def test_idempotent_and_rejected(ctx):
    u = ctx.new_user("dg")
    cid = ctx.uniq("idem")
    rep = {"client_id": cid, "kind": "manual", "message": "hi", "fingerprint": ctx.uniq("idemfp")}
    assert post(ctx, u, [rep]).json() == {"accepted": 1, "duplicates": 0, "rejected": 0}
    r = post(ctx, u, [rep, {"client_id": "bad id!", "kind": "error"}, {"client_id": "ok-id", "kind": "nope"}, "x"])
    assert r.json() == {"accepted": 0, "duplicates": 1, "rejected": 3}


def test_body_rules(ctx):
    u = ctx.new_user("dg")
    r = ctx.lan.post("/api/diagnostics", json={"reports": "no"}, headers=u.h)
    assert r.status_code == 400 and r.json()["error"] == "bad_request"
    r = post(ctx, u, [{"client_id": f"m{i}", "kind": "error"} for i in range(21)])
    assert r.status_code == 400 and r.json()["error"] == "too_many"
    assert ctx.lan.post("/api/diagnostics", json={"reports": []}).status_code == 401


def test_ack_and_reopen(ctx):
    u = ctx.new_user("dg")
    fp = ctx.uniq("ackfp")
    post(ctx, u, [{"client_id": ctx.uniq("a"), "kind": "error", "fingerprint": fp}])
    gid = groups(ctx)[fp]["id"]
    assert ctx.admin("post", f"/admin/reports/{gid}/ack").json() == {"ok": True}
    assert groups(ctx)[fp]["acked"] is True
    post(ctx, u, [{"client_id": ctx.uniq("a"), "kind": "error", "fingerprint": fp}])
    g = groups(ctx)[fp]
    assert g["acked"] is False and g["count"] == 2                  # a new report re-opens the group
    j = ctx.admin("post", "/admin/reports/ack_all").json()
    assert j["ok"] is True and j["acked"] >= 1
    lst = ctx.admin("get", "/admin/reports").json()
    assert lst["unacked"] == 0 and lst["retention_days"] == 90 and lst["total"] == len(lst["reports"])
    assert ctx.admin("post", "/admin/reports/abcdef000000/ack").status_code == 404


def test_export_text(ctx):
    j = ctx.admin("get", "/admin/reports/export?all=true").json()
    assert set(j) == {"text"} and j["text"].startswith("GymBuddy problem reports, exported ")


def test_rate_limit_per_device(ctx):
    u = ctx.new_user("dg")
    codes = [post(ctx, u, []).status_code for _ in range(21)]
    assert codes[:20] == [200] * 20 and codes[20] == 429
    r = post(ctx, u, [])
    assert r.json()["error"] == "rate_limited" and int(r.headers["retry-after"]) > 0


def test_label_corrections_consent(ctx):
    u = ctx.new_user("lc")
    r = ctx.lan.post("/api/label-corrections", json={"records": []}, headers=u.h)
    assert r.status_code == 403 and r.json()["error"] == "no_consent"
    r = ctx.lan.post("/api/label-corrections", json={"records": []},
                     headers={**u.h, "X-GymBuddy-Product-Sharing": "on"})
    assert r.status_code == 200 and r.json() == {"accepted": 0, "duplicates": 0, "rejected": 0}


def test_label_corrections_ingest_and_accuracy(ctx):
    u = ctx.new_user("lc")
    h = {**u.h, "X-GymBuddy-Product-Sharing": "yes"}
    before = ctx.admin("get", "/admin/label-corrections").json()
    rec = {"client_id": ctx.uniq("lc"), "barcode": "8901234567890", "app_version": "1.2.3", "engine": "mlkit",
           "parsed": {"energy_kcal": 450, "protein_g": 6}, "confirmed": {"energy_kcal": 450, "protein_g": 9},
           "corrected": ["protein_g"],
           "photos": [{"role": "nutrition", "lines": [{"text": "Energy 450", "conf": 0.9}]}]}
    r = ctx.lan.post("/api/label-corrections", json={"records": [rec, rec, {"client_id": "x", "barcode": "12"}]},
                     headers=h)
    assert r.json() == {"accepted": 1, "duplicates": 1, "rejected": 1}
    after = ctx.admin("get", "/admin/label-corrections").json()
    assert set(after) == {"records", "labels", "latest_at"} and after["records"] == before["records"] + 1
    acc = ctx.admin("get", "/admin/label-corrections/accuracy").json()
    for k in ("records", "labels", "overall", "fields", "by_month", "confusions", "worst_labels"):
        assert k in acc
    assert {"pair": "6<->9", "count": 1} in acc["confusions"] or any(c["pair"] == "6<->9" for c in acc["confusions"])
    # no user or device identity is stored with a correction
    assert u.id not in str(acc) and u.device_id not in str(acc)


def test_label_corrections_too_many(ctx):
    u = ctx.new_user("lc")
    r = ctx.lan.post("/api/label-corrections", json={"records": [{}] * 11},
                     headers={**u.h, "X-GymBuddy-Product-Sharing": "on"})
    assert r.status_code == 400 and r.json()["error"] == "too_many"
